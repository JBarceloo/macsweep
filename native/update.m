// Puente nativo del actualizador: descarga, firma, validación del paquete, sustitución y reapertura.
// Aquí no hay textos para la persona: se devuelven códigos y `update.blood` los explica.
#import <AppKit/AppKit.h>
#import <Foundation/Foundation.h>
#import <Security/Security.h>
#import <CommonCrypto/CommonDigest.h>
#include <errno.h>
#include <fcntl.h>
#include <mach/machine.h>
#include <signal.h>
#include <spawn.h>
#include <stdint.h>
#include <stdio.h>
#include <sys/mount.h>
#include <sys/stat.h>
#include <sys/sysctl.h>
#include <sys/xattr.h>
#include <unistd.h>

static NSString *up_string(const uint8_t *bytes, size_t len) {
    if (!bytes || len == 0) return nil;
    return [[NSString alloc] initWithBytes:bytes length:len encoding:NSUTF8StringEncoding];
}

static NSString *up_path(const uint8_t *bytes, size_t len) {
    NSString *s = up_string(bytes, len);
    return [s hasPrefix:@"/"] ? s : nil;
}

// Copia `str` entera o nada: una ruta o una clave recortada nunca se usa.
static int32_t up_copy(NSString *str, uint8_t *out, size_t cap, uint64_t *out_len) {
    if (out_len) *out_len = 0;
    NSData *data = [str dataUsingEncoding:NSUTF8StringEncoding];
    if (!data || !out || !out_len || data.length > cap) return 1;
    memcpy(out, data.bytes, data.length);
    *out_len = (uint64_t)data.length;
    return 0;
}

static NSString *up_line(id value) {
    if (![value isKindOfClass:[NSString class]]) return @"";
    return [[(NSString *)value componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]
        componentsJoinedByString:@""];
}

// Lo que dice el Info.plist del paquete en ejecución. Fuera de un `.app` la ruta queda vacía.
int32_t macsweep_update_app_info(uint8_t *out, size_t cap, uint64_t *out_len) {
    @autoreleasepool {
        NSBundle *bundle = [NSBundle mainBundle];
        NSString *path = bundle.bundlePath;
        BOOL is_app = [path.pathExtension.lowercaseString isEqualToString:@"app"];
        NSDictionary *info = is_app ? bundle.infoDictionary : @{};
        NSString *res = [NSString stringWithFormat:@"path=%@\nversion=%@\nurl=%@\nkey=%@\nlocal=%d\n",
            is_app ? up_line(path) : @"",
            up_line(info[@"CFBundleShortVersionString"]),
            up_line(info[@"MacSweepUpdateURL"]),
            up_line(info[@"MacSweepUpdateKey"]),
            [info[@"MacSweepUpdateAllowLoopback"] isEqual:@YES] ? 1 : 0];
        return up_copy(res, out, cap, out_len);
    }
}

// "arm64|x86_64" del Mac (no del proceso) y versión de macOS.
int32_t macsweep_update_machine(uint8_t *out, size_t cap, uint64_t *out_len) {
    @autoreleasepool {
        int arm = 0;
        size_t size = sizeof(arm);
        if (sysctlbyname("hw.optional.arm64", &arm, &size, NULL, 0) != 0) arm = 0;
        NSOperatingSystemVersion v = [NSProcessInfo processInfo].operatingSystemVersion;
        NSString *res = [NSString stringWithFormat:@"%s\n%ld.%ld.%ld", arm ? "arm64" : "x86_64",
            (long)v.majorVersion, (long)v.minorVersion, (long)v.patchVersion];
        return up_copy(res, out, cap, out_len);
    }
}

// ---------------------------------------------------------------------------------------------
// Descarga. HTTPS siempre; `file:` y bucle local solo si la configuración lo permite (pruebas).

static BOOL up_url_allowed(NSURL *url, BOOL allow_local) {
    NSString *scheme = url.scheme.lowercaseString;
    NSString *host = url.host.lowercaseString;
    if ([scheme isEqualToString:@"https"]) return host.length > 0;
    if (!allow_local) return NO;
    if ([scheme isEqualToString:@"file"]) return YES;
    return [scheme isEqualToString:@"http"] && ([host isEqualToString:@"127.0.0.1"] || [host isEqualToString:@"localhost"]);
}

// Estados: 0 en curso, 1 completa, 2 sin conexión, 3 demasiado grande, 4 error del servidor,
// 5 otro error, 6 dirección no segura, 7 cancelada, 8 tiempo agotado.
@interface MacSweepFetch : NSObject <NSURLSessionDataDelegate>
@property (atomic) int32_t state;
@property (atomic) int32_t httpStatus;
@property (atomic) uint64_t received;
@property (atomic) uint64_t expected;
@property uint64_t limit;
@property BOOL allowLocal;
@property int fd;
@property (strong) NSURLSessionDataTask *task;
@end

@implementation MacSweepFetch
- (void)fail:(int32_t)state {
    @synchronized (self) {
        if (self.state == 0) self.state = state;
    }
}
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task
willPerformHTTPRedirection:(NSHTTPURLResponse *)response newRequest:(NSURLRequest *)request
 completionHandler:(void (^)(NSURLRequest *))completionHandler {
    if (up_url_allowed(request.URL, self.allowLocal)) {
        completionHandler(request);
    } else {
        [self fail:6];
        completionHandler(nil);
        [task cancel];
    }
}
- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task
didReceiveResponse:(NSURLResponse *)response
 completionHandler:(void (^)(NSURLSessionResponseDisposition))completionHandler {
    if ([response isKindOfClass:[NSHTTPURLResponse class]]) {
        NSInteger code = ((NSHTTPURLResponse *)response).statusCode;
        self.httpStatus = (int32_t)code;
        if (code != 200) {
            [self fail:4];
            completionHandler(NSURLSessionResponseCancel);
            return;
        }
    }
    if (response.expectedContentLength > 0) {
        self.expected = (uint64_t)response.expectedContentLength;
        if (self.expected > self.limit) {
            [self fail:3];
            completionHandler(NSURLSessionResponseCancel);
            return;
        }
    }
    completionHandler(NSURLSessionResponseAllow);
}
- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task didReceiveData:(NSData *)data {
    if (self.state != 0) return;
    if (self.received + data.length > self.limit) {
        [self fail:3];
        [task cancel];
        return;
    }
    [data enumerateByteRangesUsingBlock:^(const void *bytes, NSRange range, BOOL *stop) {
        size_t done = 0;
        while (done < range.length) {
            ssize_t n = write(self.fd, (const uint8_t *)bytes + done, range.length - done);
            if (n <= 0) {
                [self fail:5];
                [task cancel];
                *stop = YES;
                return;
            }
            done += (size_t)n;
        }
    }];
    self.received = self.received + data.length;
}
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
    if (self.fd >= 0) {
        close(self.fd);
        self.fd = -1;
    }
    if (!error) {
        [self fail:1];
    } else if (error.code == NSURLErrorTimedOut) {
        [self fail:8];
    } else if (error.code == NSURLErrorNotConnectedToInternet || error.code == NSURLErrorCannotFindHost ||
               error.code == NSURLErrorCannotConnectToHost || error.code == NSURLErrorNetworkConnectionLost ||
               error.code == NSURLErrorDNSLookupFailed) {
        [self fail:2];
    } else if (error.code == NSURLErrorFileDoesNotExist) {
        self.httpStatus = 404;
        [self fail:4];
    } else if (error.code == NSURLErrorCancelled) {
        [self fail:7];
    } else {
        [self fail:5];
    }
    [session finishTasksAndInvalidate];
}
@end

static NSMutableDictionary<NSNumber *, MacSweepFetch *> *up_fetches(void) {
    static NSMutableDictionary *all;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ all = [NSMutableDictionary dictionary]; });
    return all;
}

static MacSweepFetch *up_fetch(uint64_t handle) {
    @synchronized (up_fetches()) {
        return up_fetches()[@(handle)];
    }
}

// Devuelve un identificador > 0; 0 si no se pudo empezar (dirección no admitida o destino ocupado).
uint64_t macsweep_update_fetch_start(const uint8_t *url, size_t url_len, const uint8_t *dest, size_t dest_len,
                                     uint64_t max_bytes, uint32_t timeout_s, uint32_t allow_local) {
    @autoreleasepool {
        NSString *s = up_string(url, url_len);
        NSString *d = up_path(dest, dest_len);
        NSURL *u = s ? [NSURL URLWithString:s] : nil;
        if (!u || !d || !up_url_allowed(u, allow_local != 0)) return 0;
        int fd = open(d.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0600);
        if (fd < 0) return 0;

        MacSweepFetch *fetch = [[MacSweepFetch alloc] init];
        fetch.limit = max_bytes;
        fetch.allowLocal = allow_local != 0;
        fetch.fd = fd;
        NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        cfg.timeoutIntervalForRequest = timeout_s < 30 ? timeout_s : 30;
        cfg.timeoutIntervalForResource = timeout_s;
        cfg.requestCachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
        cfg.waitsForConnectivity = NO;
        NSURLSession *session = [NSURLSession sessionWithConfiguration:cfg delegate:fetch delegateQueue:nil];
        fetch.task = [session dataTaskWithURL:u];

        static uint64_t next = 0;
        uint64_t handle;
        @synchronized (up_fetches()) {
            handle = ++next;
            up_fetches()[@(handle)] = fetch;
        }
        [fetch.task resume];
        return handle;
    }
}

int32_t macsweep_update_fetch_poll(uint64_t handle, uint64_t *received, uint64_t *expected, uint64_t *http) {
    @autoreleasepool {
        MacSweepFetch *fetch = up_fetch(handle);
        if (!fetch) return 5;
        int32_t state = fetch.state;
        if (received) *received = fetch.received;
        if (expected) *expected = fetch.expected;
        if (http) *http = (uint64_t)fetch.httpStatus;
        return state;
    }
}

// Cancela si sigue en curso y libera el identificador.
int32_t macsweep_update_fetch_end(uint64_t handle) {
    @autoreleasepool {
        MacSweepFetch *fetch = up_fetch(handle);
        if (!fetch) return 1;
        if (fetch.state == 0) {
            [fetch fail:7];
            [fetch.task cancel];
        }
        @synchronized (up_fetches()) {
            [up_fetches() removeObjectForKey:@(handle)];
        }
        return 0;
    }
}

// ---------------------------------------------------------------------------------------------
// Autenticidad.

// ECDSA P-256 / SHA-256 sobre los bytes exactos. `key` es el punto público X9.63 en base64.
int32_t macsweep_update_verify(const uint8_t *data, size_t data_len, const uint8_t *sig, size_t sig_len,
                               const uint8_t *key, size_t key_len) {
    @autoreleasepool {
        NSString *b64 = up_string(key, key_len);
        NSData *point = b64 ? [[NSData alloc] initWithBase64EncodedString:b64 options:0] : nil;
        if (!point || point.length != 65 || !data || data_len == 0 || !sig || sig_len == 0) return 1;
        NSDictionary *attrs = @{
            (__bridge NSString *)kSecAttrKeyType: (__bridge NSString *)kSecAttrKeyTypeECSECPrimeRandom,
            (__bridge NSString *)kSecAttrKeyClass: (__bridge NSString *)kSecAttrKeyClassPublic,
            (__bridge NSString *)kSecAttrKeySizeInBits: @256,
        };
        SecKeyRef pub = SecKeyCreateWithData((__bridge CFDataRef)point, (__bridge CFDictionaryRef)attrs, NULL);
        if (!pub) return 1;
        NSData *msg = [NSData dataWithBytes:data length:data_len];
        NSData *signature = [NSData dataWithBytes:sig length:sig_len];
        Boolean ok = SecKeyVerifySignature(pub, kSecKeyAlgorithmECDSASignatureMessageX962SHA256,
                                           (__bridge CFDataRef)msg, (__bridge CFDataRef)signature, NULL);
        CFRelease(pub);
        return ok ? 0 : 1;
    }
}

// SHA-256 en hexadecimal y tamaño de un archivo normal.
int32_t macsweep_update_sha256(const uint8_t *path, size_t path_len, uint8_t *out, size_t cap, uint64_t *out_len,
                               uint64_t *size) {
    if (out_len) *out_len = 0;
    if (size) *size = 0;
    @autoreleasepool {
        NSString *p = up_path(path, path_len);
        if (!p || !size) return 1;
        int fd = open(p.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW);
        if (fd < 0) return 1;
        CC_SHA256_CTX ctx;
        CC_SHA256_Init(&ctx);
        static const size_t chunk = 65536;
        NSMutableData *buf = [NSMutableData dataWithLength:chunk];
        uint64_t total = 0;
        ssize_t n;
        while ((n = read(fd, buf.mutableBytes, chunk)) > 0) {
            CC_SHA256_Update(&ctx, buf.bytes, (CC_LONG)n);
            total += (uint64_t)n;
        }
        close(fd);
        if (n < 0) return 1;
        unsigned char digest[CC_SHA256_DIGEST_LENGTH];
        CC_SHA256_Final(digest, &ctx);
        NSMutableString *hex = [NSMutableString stringWithCapacity:64];
        for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) [hex appendFormat:@"%02x", digest[i]];
        *size = total;
        return up_copy(hex, out, cap, out_len);
    }
}

// ---------------------------------------------------------------------------------------------
// Preparación e instalación.

// Carpeta temporal nueva en el mismo volumen que la app instalada.
int32_t macsweep_update_make_staging(const uint8_t *installed, size_t len, uint8_t *out, size_t cap, uint64_t *out_len) {
    if (out_len) *out_len = 0;
    @autoreleasepool {
        NSString *p = up_path(installed, len);
        if (!p) return 1;
        NSURL *dir = [[NSFileManager defaultManager] URLForDirectory:NSItemReplacementDirectory
                                                            inDomain:NSUserDomainMask
                                                   appropriateForURL:[NSURL fileURLWithPath:p]
                                                              create:YES
                                                               error:nil];
        if (!dir) return 1;
        return up_copy(dir.path, out, cap, out_len);
    }
}

// Solo borra carpetas creadas por la función anterior.
int32_t macsweep_update_remove_staging(const uint8_t *path, size_t len) {
    @autoreleasepool {
        NSString *p = up_path(path, len);
        if (!p || ![p containsString:@"/TemporaryItems/"] || [p containsString:@"/../"]) return 1;
        return [[NSFileManager defaultManager] removeItemAtPath:p error:nil] ? 0 : 1;
    }
}

// 0 se puede, 1 translocada, 2 volumen de solo lectura, 3 sin permiso, 4 sin espacio, 5 no es un `.app`.
int32_t macsweep_update_can_install(const uint8_t *path, size_t len, uint64_t need_bytes) {
    @autoreleasepool {
        NSString *p = up_path(path, len);
        struct stat st;
        if (!p || ![p.pathExtension.lowercaseString isEqualToString:@"app"] ||
            lstat(p.fileSystemRepresentation, &st) != 0 || !S_ISDIR(st.st_mode)) return 5;
        if ([p containsString:@"/AppTranslocation/"]) return 1;
        NSString *parent = p.stringByDeletingLastPathComponent;
        struct statfs fs;
        if (statfs(parent.fileSystemRepresentation, &fs) != 0) return 3;
        if (fs.f_flags & MNT_RDONLY) return 2;
        if (access(parent.fileSystemRepresentation, W_OK) != 0 || access(p.fileSystemRepresentation, W_OK) != 0 ||
            access([p stringByAppendingPathComponent:@"Contents"].fileSystemRepresentation, W_OK) != 0 ||
            (st.st_flags & (UF_IMMUTABLE | SF_IMMUTABLE))) return 3;
        if ((uint64_t)fs.f_bavail * (uint64_t)fs.f_bsize < need_bytes) return 4;
        return 0;
    }
}

static const SecCSFlags up_check_flags = kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode;

// Ningún enlace puede salir del paquete, y solo se admiten carpetas, archivos y enlaces.
static BOOL up_contained(NSString *app) {
    char root[PATH_MAX];
    if (!realpath(app.fileSystemRepresentation, root)) return NO;
    NSString *prefix = [[NSString stringWithUTF8String:root] stringByAppendingString:@"/"];
    __block BOOL readable = YES;
    NSDirectoryEnumerator<NSURL *> *en = [[NSFileManager defaultManager]
        enumeratorAtURL:[NSURL fileURLWithPath:app isDirectory:YES]
        includingPropertiesForKeys:nil
        options:0
        errorHandler:^BOOL(NSURL *url, NSError *error) {
            readable = NO;
            return NO;
        }];
    if (!en) return NO;
    NSUInteger seen = 0;
    for (NSURL *url in en) {
        if (++seen > 20000) return NO;
        struct stat st;
        const char *path = url.fileSystemRepresentation;
        if (lstat(path, &st) != 0) return NO;
        if (S_ISLNK(st.st_mode)) {
            char target[PATH_MAX];
            if (!realpath(path, target)) return NO;
            if (![[NSString stringWithUTF8String:target] hasPrefix:prefix]) return NO;
        } else if (!S_ISDIR(st.st_mode) && !S_ISREG(st.st_mode)) {
            return NO;
        }
    }
    return readable;
}

// Valida `app`: 0 bien, 1 no es una carpeta, 2 enlaces que salen, 3 otro identificador,
// 4 otra versión, 5 firma no válida, 6 sin código para este Mac.
int32_t macsweep_update_validate(const uint8_t *path, size_t path_len, const uint8_t *bundle_id, size_t id_len,
                                 const uint8_t *version, size_t version_len, uint32_t want_arm) {
    @autoreleasepool {
        NSString *p = up_path(path, path_len);
        NSString *wanted_id = up_string(bundle_id, id_len);
        NSString *wanted_version = up_string(version, version_len);
        struct stat st;
        if (!p || lstat(p.fileSystemRepresentation, &st) != 0 || !S_ISDIR(st.st_mode)) return 1;
        if (!up_contained(p)) return 2;
        NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:[p stringByAppendingPathComponent:@"Contents/Info.plist"]];
        if (!wanted_id || ![info[@"CFBundleIdentifier"] isEqual:wanted_id]) return 3;
        if (!wanted_version || ![info[@"CFBundleShortVersionString"] isEqual:wanted_version]) return 4;
        SecStaticCodeRef code = NULL;
        if (SecStaticCodeCreateWithPath((__bridge CFURLRef)[NSURL fileURLWithPath:p], kSecCSDefaultFlags, &code) != errSecSuccess) return 5;
        OSStatus valid = SecStaticCodeCheckValidity(code, up_check_flags, NULL);
        CFRelease(code);
        if (valid != errSecSuccess) return 5;
        NSString *exe = info[@"CFBundleExecutable"];
        if (![exe isKindOfClass:[NSString class]] || [exe containsString:@"/"]) return 6;
        NSString *binary = [[p stringByAppendingPathComponent:@"Contents/MacOS"] stringByAppendingPathComponent:exe];
        CFArrayRef archs = CFBundleCopyExecutableArchitecturesForURL((__bridge CFURLRef)[NSURL fileURLWithPath:binary]);
        NSArray *list = CFBridgingRelease(archs);
        cpu_type_t cpu = want_arm ? CPU_TYPE_ARM64 : CPU_TYPE_X86_64;
        return [list containsObject:@(cpu)] ? 0 : 6;
    }
}

// 1 si `candidate` cumple el requisito designado de `installed` (macOS conservará los permisos).
int32_t macsweep_update_same_identity(const uint8_t *installed, size_t installed_len,
                                      const uint8_t *candidate, size_t candidate_len) {
    @autoreleasepool {
        NSString *a = up_path(installed, installed_len);
        NSString *b = up_path(candidate, candidate_len);
        if (!a || !b) return 0;
        SecStaticCodeRef old_code = NULL, new_code = NULL;
        SecRequirementRef requirement = NULL;
        int32_t same = 0;
        if (SecStaticCodeCreateWithPath((__bridge CFURLRef)[NSURL fileURLWithPath:a], kSecCSDefaultFlags, &old_code) == errSecSuccess &&
            SecStaticCodeCreateWithPath((__bridge CFURLRef)[NSURL fileURLWithPath:b], kSecCSDefaultFlags, &new_code) == errSecSuccess &&
            SecCodeCopyDesignatedRequirement(old_code, kSecCSDefaultFlags, &requirement) == errSecSuccess) {
            same = SecStaticCodeCheckValidity(new_code, up_check_flags, requirement) == errSecSuccess ? 1 : 0;
        }
        if (requirement) CFRelease(requirement);
        if (new_code) CFRelease(new_code);
        if (old_code) CFRelease(old_code);
        return same;
    }
}

// El contenido ya se verificó con la firma de la publicación: que Gatekeeper no vuelva a preguntar.
int32_t macsweep_update_clear_quarantine(const uint8_t *path, size_t len) {
    @autoreleasepool {
        NSString *p = up_path(path, len);
        if (!p) return 1;
        removexattr(p.fileSystemRepresentation, "com.apple.quarantine", XATTR_NOFOLLOW);
        NSDirectoryEnumerator<NSURL *> *en = [[NSFileManager defaultManager]
            enumeratorAtURL:[NSURL fileURLWithPath:p isDirectory:YES]
            includingPropertiesForKeys:nil options:0 errorHandler:nil];
        for (NSURL *url in en) removexattr(url.fileSystemRepresentation, "com.apple.quarantine", XATTR_NOFOLLOW);
        return 0;
    }
}

// Intercambia las dos rutas de una sola vez: en la de destino siempre hay una app completa.
// Devuelve 0 o el errno.
int32_t macsweep_update_swap(const uint8_t *staged, size_t staged_len, const uint8_t *installed, size_t installed_len) {
    @autoreleasepool {
        NSString *a = up_path(staged, staged_len);
        NSString *b = up_path(installed, installed_len);
        if (!a || !b) return EINVAL;
        if (renamex_np(a.fileSystemRepresentation, b.fileSystemRepresentation, RENAME_SWAP) == 0) return 0;
        int err = errno;
        if (err != ENOTSUP) return err ? err : EIO;
        // Volúmenes sin intercambio atómico (HFS+): apartar, poner y deshacer si falla.
        NSString *aside = [a stringByAppendingString:@".anterior"];
        if (rename(b.fileSystemRepresentation, aside.fileSystemRepresentation) != 0) return errno ? errno : EIO;
        if (rename(a.fileSystemRepresentation, b.fileSystemRepresentation) != 0) {
            err = errno;
            rename(aside.fileSystemRepresentation, b.fileSystemRepresentation);
            return err ? err : EIO;
        }
        rename(aside.fileSystemRepresentation, a.fileSystemRepresentation);
        return 0;
    }
}

// ---------------------------------------------------------------------------------------------
// Reapertura. Sin intérprete de órdenes: argumentos separados y ninguna ruta recibida de fuera.

extern char **environ;

// Lanza el ejecutable de la app instalada, que esperará a que este proceso termine.
int32_t macsweep_update_spawn_relaunch(const uint8_t *app, size_t len) {
    @autoreleasepool {
        NSString *p = up_path(app, len);
        if (!p) return 1;
        NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:[p stringByAppendingPathComponent:@"Contents/Info.plist"]];
        NSString *exe = info[@"CFBundleExecutable"];
        if (![exe isKindOfClass:[NSString class]] || [exe containsString:@"/"]) return 1;
        NSString *binary = [[p stringByAppendingPathComponent:@"Contents/MacOS"] stringByAppendingPathComponent:exe];
        char pid[16];
        snprintf(pid, sizeof(pid), "%d", (int)getpid());
        char *argv[] = { (char *)binary.fileSystemRepresentation, "--relaunch-after", pid, NULL };
        posix_spawn_file_actions_t files;
        posix_spawn_file_actions_init(&files);
        posix_spawn_file_actions_addopen(&files, 0, "/dev/null", O_RDONLY, 0);
        posix_spawn_file_actions_addopen(&files, 1, "/dev/null", O_WRONLY, 0);
        posix_spawn_file_actions_addopen(&files, 2, "/dev/null", O_WRONLY, 0);
        posix_spawnattr_t attr;
        posix_spawnattr_init(&attr);
        posix_spawnattr_setflags(&attr, POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT);
        pid_t child = 0;
        int rc = posix_spawn(&child, argv[0], &files, &attr, argv, environ);
        posix_spawnattr_destroy(&attr);
        posix_spawn_file_actions_destroy(&files);
        return rc == 0 ? 0 : 1;
    }
}

// Lo ejecuta el proceso lanzado arriba: espera a `pid` y abre su propio paquete.
int32_t macsweep_update_open_after(uint64_t pid) {
    @autoreleasepool {
        if (pid <= 1 || pid > INT32_MAX) return 1;
        NSString *app = [NSBundle mainBundle].bundlePath;
        if (![app.pathExtension.lowercaseString isEqualToString:@"app"]) return 1;
        for (int i = 0; kill((pid_t)pid, 0) == 0 || errno != ESRCH; i++) {
            if (i >= 1200) return 1;
            usleep(100000);
        }
        NSTask *task = [[NSTask alloc] init];
        task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/open"];
        task.arguments = @[@"-n", app];
        if (![task launchAndReturnError:nil]) return 1;
        [task waitUntilExit];
        return task.terminationStatus == 0 ? 0 : 1;
    }
}
