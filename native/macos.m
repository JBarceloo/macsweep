#import <AppKit/AppKit.h>
#import <Foundation/Foundation.h>
#import <Security/Security.h>
#include <errno.h>
#include <fcntl.h>
#include <libproc.h>
#include <limits.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/attr.h>
#include <sys/mount.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <unistd.h>

typedef struct {
    uint64_t container_total;
    uint64_t container_free;
    uint64_t data_used;
    uint64_t important_avail;
    uint64_t purgeable;
    uint32_t valid;
    uint32_t reserved;
} MacSweepVolumeStats;

static void copy_nsstring(NSString *str, uint8_t *out, size_t cap, uint64_t *out_len) {
    if (!out || cap == 0 || !out_len) {
        if (out_len) *out_len = 0;
        return;
    }
    if (!str) {
        *out_len = 0;
        return;
    }
    NSData *data = [str dataUsingEncoding:NSUTF8StringEncoding];
    size_t n = data.length;
    if (n > cap) n = cap;
    if (n > 0) memcpy(out, data.bytes, n);
    *out_len = (uint64_t)n;
}

static NSString *nsstring_from_bytes(const uint8_t *bytes, size_t len) {
    if (!bytes || len == 0) return nil;
    return [[NSString alloc] initWithBytes:bytes length:len encoding:NSUTF8StringEncoding];
}

// Impide a nivel de kernel que el proceso materialice archivos dataless de iCloud.
int32_t macsweep_disable_dataless_materialization(void) {
#ifdef IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES
    return setiopolicy_np(
        IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES,
        IOPOL_SCOPE_PROCESS,
        IOPOL_MATERIALIZE_DATALESS_FILES_OFF
    );
#else
    return 0;
#endif
}

int32_t macsweep_is_dark_mode(void) {
    @autoreleasepool {
        NSString *style = [[NSUserDefaults standardUserDefaults] stringForKey:@"AppleInterfaceStyle"];
        if (style && [style caseInsensitiveCompare:@"Dark"] == NSOrderedSame) {
            return 1;
        }
        return 0;
    }
}

// Sonda no intrusiva de Acceso total al disco: no dispara avisos TCC.
int32_t macsweep_has_full_disk_access(void) {
    int fd = open("/Library/Application Support/com.apple.TCC/TCC.db", O_RDONLY);
    if (fd >= 0) {
        close(fd);
        return 1;
    }
    if (errno == EPERM || errno == EACCES) {
        return 0;
    }
    @autoreleasepool {
        NSString *fallback = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/com.apple.TCC/TCC.db"];
        int ufd = open(fallback.fileSystemRepresentation, O_RDONLY);
        if (ufd >= 0) {
            close(ufd);
            return 1;
        }
    }
    return 0;
}

int32_t macsweep_open_fda_settings(void) {
    @autoreleasepool {
        NSURL *url = [NSURL URLWithString:@"x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"];
        if (!url) return 1;
        BOOL ok = [[NSWorkspace sharedWorkspace] openURL:url];
        return ok ? 0 : 1;
    }
}

int32_t macsweep_volume_stats(MacSweepVolumeStats *out) {
    if (!out) return 1;
    memset(out, 0, sizeof(*out));
    const char *data_path = "/System/Volumes/Data";
    struct statfs st;
    if (statfs(data_path, &st) != 0) {
        data_path = "/";
        if (statfs(data_path, &st) != 0) return 1;
    }
    uint64_t bsize = (uint64_t)st.f_bsize;
    out->container_total = bsize * (uint64_t)st.f_blocks;
    out->container_free = bsize * (uint64_t)st.f_bavail;

    struct attrlist al;
    memset(&al, 0, sizeof(al));
    al.bitmapcount = ATTR_BIT_MAP_COUNT;
    al.volattr = ATTR_VOL_INFO | ATTR_VOL_SPACEUSED;

    struct {
        uint32_t length;
        off_t space_used;
    } __attribute__((aligned(4), packed)) volbuf;
    memset(&volbuf, 0, sizeof(volbuf));

    if (getattrlist(data_path, &al, &volbuf, sizeof(volbuf), 0) == 0 && volbuf.space_used >= 0) {
        out->data_used = (uint64_t)volbuf.space_used;
    }

    @autoreleasepool {
        NSURL *url = [NSURL fileURLWithPath:[NSString stringWithUTF8String:data_path]];
        id val = nil;
        NSError *err = nil;
        if ([url getResourceValue:&val forKey:NSURLVolumeAvailableCapacityForImportantUsageKey error:&err] &&
            [val isKindOfClass:[NSNumber class]]) {
            uint64_t important = [(NSNumber *)val unsignedLongLongValue];
            out->important_avail = important;
            if (important > out->container_free) {
                out->purgeable = important - out->container_free;
            }
        }
    }
    out->valid = (out->container_total > 0) ? 1 : 0;
    return out->valid ? 0 : 1;
}

// Mueve una ruta a la Papelera del usuario vía NSFileManager.
// Retorna: 0 = ok, 1 = permiso denegado, 2 = otro error.
int32_t macsweep_trash_path(
    const uint8_t *path, size_t path_len,
    uint8_t *dest_out, size_t dest_cap, uint64_t *dest_len,
    uint8_t *err_out, size_t err_cap, uint64_t *err_len
) {
    if (dest_len) *dest_len = 0;
    if (err_len) *err_len = 0;
    @autoreleasepool {
        NSString *p = nsstring_from_bytes(path, path_len);
        if (!p || ![p hasPrefix:@"/"]) {
            copy_nsstring(@"Ruta inválida", err_out, err_cap, err_len);
            return 2;
        }
        NSURL *url = [NSURL fileURLWithPath:p];
        NSURL *resulting = nil;
        NSError *error = nil;
        NSFileManager *fm = [[NSFileManager alloc] init];
        BOOL ok = [fm trashItemAtURL:url resultingItemURL:&resulting error:&error];
        if (ok) {
            copy_nsstring(resulting ? resulting.path : @"", dest_out, dest_cap, dest_len);
            return 0;
        }
        copy_nsstring(error ? error.localizedDescription : @"No se pudo mover a la Papelera", err_out, err_cap, err_len);
        if (error) {
            NSError *underlying = error.userInfo[NSUnderlyingErrorKey];
            if (([error.domain isEqualToString:NSCocoaErrorDomain] && error.code == NSFileWriteNoPermissionError) ||
                (underlying && [underlying.domain isEqualToString:NSPOSIXErrorDomain] &&
                 (underlying.code == EACCES || underlying.code == EPERM))) {
                return 1;
            }
        }
        return 2;
    }
}

// Delega el movimiento a Finder por Apple Events (muestra Touch ID / contraseña para apps de root)
// y devuelve la ruta real dentro de la Papelera si Finder la proporciona (A3).
// Retorna: 0 = ok (verificado que el origen desapareció), 1 = cancelado (-128),
//          2 = Automatización denegada (-1743), 3 = timeout (-1712), 4 = otro error.
int32_t macsweep_trash_via_finder(
    const uint8_t *path, size_t path_len,
    uint8_t *dest_out, size_t dest_cap, uint64_t *dest_len,
    uint8_t *err_out, size_t err_cap, uint64_t *err_len
) {
    if (dest_len) *dest_len = 0;
    if (err_len) *err_len = 0;
    @autoreleasepool {
        NSString *p = nsstring_from_bytes(path, path_len);
        if (!p || ![p hasPrefix:@"/"]) {
            copy_nsstring(@"Ruta inválida", err_out, err_cap, err_len);
            return 4;
        }
        NSTask *task = [[NSTask alloc] init];
        task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/osascript"];
        task.arguments = @[
            @"-e", @"on run argv",
            @"-e", @"set sourceItem to (POSIX file (item 1 of argv)) as alias",
            @"-e", @"tell application \"Finder\" to set movedItem to delete sourceItem",
            @"-e", @"try",
            @"-e", @"return POSIX path of (movedItem as alias)",
            @"-e", @"on error",
            @"-e", @"return \"\"",
            @"-e", @"end try",
            @"-e", @"end run",
            @"--", p
        ];
        NSPipe *outPipe = [NSPipe pipe];
        NSPipe *errPipe = [NSPipe pipe];
        task.standardOutput = outPipe;
        task.standardError = errPipe;

        NSError *launchErr = nil;
        if (![task launchAndReturnError:&launchErr]) {
            copy_nsstring(launchErr ? launchErr.localizedDescription : @"No se pudo lanzar osascript", err_out, err_cap, err_len);
            return 4;
        }
        [task waitUntilExit];
        NSData *outData = [[outPipe fileHandleForReading] readDataToEndOfFile];
        NSString *stdoutStr = [[NSString alloc] initWithData:outData encoding:NSUTF8StringEncoding];
        NSString *destTrimmed = [stdoutStr stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];

        NSData *errData = [[errPipe fileHandleForReading] readDataToEndOfFile];
        NSString *stderrStr = [[NSString alloc] initWithData:errData encoding:NSUTF8StringEncoding];
        NSString *trimmed = [stderrStr stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];

        if (task.terminationStatus == 0) {
            NSFileManager *fm = [[NSFileManager alloc] init];
            if (![fm fileExistsAtPath:p]) {
                while (destTrimmed.length > 1 && [destTrimmed hasSuffix:@"/"]) {
                    destTrimmed = [destTrimmed substringToIndex:destTrimmed.length - 1];
                }
                // Solo una ruta completa y existente cuenta; si no, queda como desconocida (A3).
                if ([destTrimmed hasPrefix:@"/"] && ![destTrimmed isEqualToString:p] &&
                    [destTrimmed lengthOfBytesUsingEncoding:NSUTF8StringEncoding] <= dest_cap &&
                    [fm fileExistsAtPath:destTrimmed]) {
                    copy_nsstring(destTrimmed, dest_out, dest_cap, dest_len);
                }
                return 0;
            }
            copy_nsstring(@"Finder terminó sin error pero el elemento sigue en su ubicación original.", err_out, err_cap, err_len);
            return 4;
        }
        copy_nsstring(trimmed.length > 0 ? trimmed : @"Finder no pudo mover el elemento", err_out, err_cap, err_len);
        if ([trimmed containsString:@"(-128)"]) return 1;
        if ([trimmed containsString:@"(-1743)"]) return 2;
        if ([trimmed containsString:@"(-1712)"]) return 3;
        return 4;
    }
}

// Devuelve algo de la Papelera a su sitio sin pisar nunca lo que ya haya allí (RENAME_EXCL).
// Retorna 0 si se movió o el `errno` del fallo.
int32_t macsweep_restore_item(const uint8_t *from, size_t from_len, const uint8_t *to, size_t to_len) {
    @autoreleasepool {
        NSString *src = nsstring_from_bytes(from, from_len);
        NSString *dst = nsstring_from_bytes(to, to_len);
        if (![src hasPrefix:@"/"] || ![dst hasPrefix:@"/"]) return EINVAL;
        return renamex_np(src.fileSystemRepresentation, dst.fileSystemRepresentation, RENAME_EXCL) == 0 ? 0 : errno;
    }
}

int32_t macsweep_reveal_path(const uint8_t *path, size_t path_len) {
    @autoreleasepool {
        NSString *p = nsstring_from_bytes(path, path_len);
        if (!p || ![p hasPrefix:@"/"]) return 1;
        NSURL *url = [NSURL fileURLWithPath:p];
        [[NSWorkspace sharedWorkspace] activateFileViewerSelectingURLs:@[url]];
        return 0;
    }
}

int32_t macsweep_open_trash(void) {
    @autoreleasepool {
        NSString *trash = [NSHomeDirectory() stringByAppendingPathComponent:@".Trash"];
        NSURL *url = [NSURL fileURLWithPath:trash];
        BOOL ok = [[NSWorkspace sharedWorkspace] openURL:url];
        return ok ? 0 : 1;
    }
}

// Añade una línea al registro local de Papelera con O_APPEND y permisos 0600.
int32_t macsweep_append_log_line(const uint8_t *path, size_t path_len, const uint8_t *line, size_t line_len) {
    @autoreleasepool {
        NSString *p = nsstring_from_bytes(path, path_len);
        if (!p || ![p hasPrefix:@"/"]) return 1;
        int fd = open(p.fileSystemRepresentation, O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW, 0600);
        if (fd < 0) return 1;
        size_t written = 0;
        while (written < line_len) {
            ssize_t n = write(fd, line + written, line_len - written);
            if (n <= 0) {
                close(fd);
                return 1;
            }
            written += (size_t)n;
        }
        close(fd);
        return 0;
    }
}

// Lista bundle IDs y rutas (bundleURL / executableURL) de todas las apps y helpers abiertos (A2).
// Formato por línea: "id=<bundle_id>" o "path=<ruta>". Devuelve 1 si se truncó (M2).
int32_t macsweep_running_bundle_ids(uint8_t *out, size_t cap, uint64_t *out_len) {
    if (out_len) *out_len = 0;
    @autoreleasepool {
        NSArray<NSRunningApplication *> *apps = [[NSWorkspace sharedWorkspace] runningApplications];
        NSMutableString *buf = [NSMutableString string];
        for (NSRunningApplication *app in apps) {
            NSString *bid = app.bundleIdentifier;
            if (bid && bid.length > 0) {
                [buf appendFormat:@"id=%@\n", bid];
            }
            NSString *bpath = app.bundleURL.path;
            if (bpath && bpath.length > 0) {
                [buf appendFormat:@"path=%@\n", bpath];
            }
            NSString *epath = app.executableURL.path;
            if (epath && epath.length > 0 && ![epath isEqualToString:bpath]) {
                [buf appendFormat:@"path=%@\n", epath];
            }
        }
        // Procesos auxiliares que no son "apps" para LaunchServices (A2): todo ejecutable
        // que corra desde dentro de un paquete `.app`.
        BOOL incomplete = NO;
        int bytes = proc_listallpids(NULL, 0);
        if (bytes <= 0) {
            incomplete = YES;
        } else {
            int cap_pids = bytes + 512;
            pid_t *pids = calloc((size_t)cap_pids, sizeof(pid_t));
            int count = pids ? proc_listallpids(pids, cap_pids * (int)sizeof(pid_t)) : -1;
            if (count <= 0 || count >= cap_pids) incomplete = YES;
            for (int i = 0; i < count; i++) {
                char pathbuf[PROC_PIDPATHINFO_MAXSIZE];
                if (proc_pidpath(pids[i], pathbuf, sizeof(pathbuf)) <= 0) continue;
                if (!strstr(pathbuf, ".app/")) continue;
                NSString *pp = [NSString stringWithUTF8String:pathbuf];
                if (pp) [buf appendFormat:@"path=%@\n", pp];
            }
            free(pids);
        }
        NSData *data = [buf dataUsingEncoding:NSUTF8StringEncoding];
        BOOL truncated = (data.length > cap);
        copy_nsstring(buf, out, cap, out_len);
        return (truncated || incomplete) ? 1 : 0;
    }
}

// Acumula Team ID y `application-groups` de la firma de `codeUrl`.
// Devuelve NO si no se pudo leer: el llamador debe tratar la inspección como incompleta.
static BOOL collect_signing_groups(NSURL *codeUrl, NSMutableSet<NSString *> *groups, NSString **teamOut) {
    SecStaticCodeRef staticCode = NULL;
    if (SecStaticCodeCreateWithPath((__bridge CFURLRef)codeUrl, kSecCSDefaultFlags, &staticCode) != errSecSuccess || staticCode == NULL) {
        return NO;
    }
    BOOL ok = NO;
    CFDictionaryRef signInfo = NULL;
    if (SecCodeCopySigningInformation(staticCode, kSecCSSigningInformation, &signInfo) == errSecSuccess && signInfo != NULL) {
        ok = YES;
        NSDictionary *sdict = (__bridge NSDictionary *)signInfo;
        if (teamOut && (*teamOut).length == 0) {
            NSString *tid = sdict[(__bridge NSString *)kSecCodeInfoTeamIdentifier];
            if ([tid isKindOfClass:[NSString class]]) *teamOut = tid;
        }
        NSDictionary *ent = sdict[(__bridge NSString *)kSecCodeInfoEntitlementsDict];
        if ([ent isKindOfClass:[NSDictionary class]]) {
            id ag = ent[@"com.apple.security.application-groups"];
            if ([ag isKindOfClass:[NSString class]]) ag = @[ag];
            if ([ag isKindOfClass:[NSArray class]]) {
                for (id g in (NSArray *)ag) {
                    if ([g isKindOfClass:[NSString class]] && ((NSString *)g).length > 0) {
                        [groups addObject:(NSString *)g];
                    }
                }
            }
        } else {
            // Hay un bloque de permisos (cabecera de 8 bytes + contenido) pero no se pudo interpretar.
            NSData *raw = sdict[(__bridge NSString *)kSecCodeInfoEntitlements];
            if ([raw isKindOfClass:[NSData class]] && raw.length > 8) ok = NO;
        }
        CFRelease(signInfo);
    }
    CFRelease(staticCode);
    return ok;
}

static NSString *sanitize_kv_value(NSString *s) {
    if (!s) return @"";
    NSString *no_nl = [[s stringByReplacingOccurrencesOfString:@"\n" withString:@" "]
                          stringByReplacingOccurrencesOfString:@"\r" withString:@" "];
    return [no_nl stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
}

static BOOL is_macho_file(NSString *path) {
    int fd = open(path.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW);
    if (fd < 0) return NO;
    uint32_t magic = 0;
    ssize_t n = read(fd, &magic, sizeof(magic));
    close(fd);
    if (n != (ssize_t)sizeof(magic)) return NO;
    // Mach-O de 32/64 bits (ambos órdenes) y binarios universales.
    return magic == 0xfeedface || magic == 0xfeedfacf || magic == 0xcefaedfe || magic == 0xcffaedfe ||
           magic == 0xbebafeca || magic == 0xbfbafeca;
}

static NSDictionary *bundle_info_plist(NSString *bundle) {
    NSDictionary *d = [NSDictionary dictionaryWithContentsOfFile:[bundle stringByAppendingPathComponent:@"Contents/Info.plist"]];
    if (!d) d = [NSDictionary dictionaryWithContentsOfFile:[bundle stringByAppendingPathComponent:@"Info.plist"]];
    return d;
}

#define MACSWEEP_MAX_ENTRIES 600000
#define MACSWEEP_MAX_BINARIES 4000

// Recorre TODO el código anidado de un paquete (.app, .appex, .xpc, extensiones y ejecutables
// sueltos), sin seguir enlaces. Devuelve NO si algo no se pudo leer o se superó un límite.
static BOOL walk_nested_code(
    NSString *root, NSString *mainId,
    NSMutableSet<NSString *> *groups, NSString **team,
    NSMutableSet<NSString *> *extraIds, NSMutableSet<NSString *> *nestedNames
) {
    __block BOOL ok = YES;
    NSFileManager *fm = [[NSFileManager alloc] init];
    NSArray<NSURLResourceKey> *keys = @[NSURLIsDirectoryKey, NSURLIsRegularFileKey];
    NSDirectoryEnumerator<NSURL *> *en = [fm enumeratorAtURL:[NSURL fileURLWithPath:root isDirectory:YES]
                                  includingPropertiesForKeys:keys
                                                     options:0
                                                errorHandler:^BOOL(NSURL *url, NSError *error) {
        ok = NO;
        return YES;
    }];
    if (!en) return NO;
    NSUInteger seen = 0, binaries = 0;
    for (NSURL *url in en) {
        @autoreleasepool {
            if (++seen > MACSWEEP_MAX_ENTRIES) return NO;
            NSNumber *isDir = nil, *isReg = nil;
            if (![url getResourceValue:&isDir forKey:NSURLIsDirectoryKey error:nil]) { ok = NO; continue; }
            NSString *path = url.path;
            NSString *name = path.lastPathComponent;
            NSString *ext = name.pathExtension.lowercaseString;
            if (isDir.boolValue) {
                if ([ext isEqualToString:@"lproj"]) { [en skipDescendants]; continue; }
                BOOL isApp = [ext isEqualToString:@"app"];
                if (isApp || [ext isEqualToString:@"appex"] || [ext isEqualToString:@"xpc"] ||
                    [ext isEqualToString:@"systemextension"]) {
                    NSDictionary *sub = bundle_info_plist(path);
                    // Sin Info.plist no es un paquete real (p. ej. una carpeta llamada `algo.app`).
                    if (![sub isKindOfClass:[NSDictionary class]]) continue;
                    if (!collect_signing_groups(url, groups, team)) ok = NO;
                    NSString *sid = sub[@"CFBundleIdentifier"];
                    if ([sid isKindOfClass:[NSString class]] && sid.length > 0 && ![sid isEqualToString:mainId]) {
                        [extraIds addObject:sid];
                    }
                    if (isApp) [nestedNames addObject:[name stringByDeletingPathExtension]];
                }
                continue;
            }
            if (![url getResourceValue:&isReg forKey:NSURLIsRegularFileKey error:nil] || !isReg.boolValue) continue;
            if ([ext isEqualToString:@"dylib"] || [ext isEqualToString:@"so"] || [ext isEqualToString:@"node"]) continue;
            struct stat fst;
            if (lstat(path.fileSystemRepresentation, &fst) != 0) { ok = NO; continue; }
            if ((fst.st_mode & 0111) == 0 || !is_macho_file(path)) continue;
            if (++binaries > MACSWEEP_MAX_BINARIES) return NO;
            if (!collect_signing_groups(url, groups, team)) ok = NO;
            // Ayudantes privilegiados: el nombre del archivo es su identificador.
            NSString *parent = path.stringByDeletingLastPathComponent.lastPathComponent;
            if ([parent isEqualToString:@"LaunchServices"] && [name componentsSeparatedByString:@"."].count >= 3 &&
                ![name isEqualToString:mainId]) {
                [extraIds addObject:name];
            }
        }
    }
    return ok;
}

// Inspecciona un paquete `.app`: lee Info.plist (estándar o WrappedBundle iOS), Team ID y
// `application-groups` de la firma del paquete y de TODO su código anidado (C2), propietario,
// flags inmutable/restringido, ruta real y nombre de Finder (B1).
// Retorna: 0 = ok, 1 = error, 2 = sin Info.plist, 3 = salida truncada (M2).
int32_t macsweep_inspect_app_bundle(
    const uint8_t *path, size_t path_len,
    uint8_t *out, size_t cap, uint64_t *out_len
) {
    if (out_len) *out_len = 0;
    @autoreleasepool {
        NSString *p = nsstring_from_bytes(path, path_len);
        if (!p || ![p hasPrefix:@"/"]) return 1;

        struct stat st;
        if (lstat(p.fileSystemRepresentation, &st) != 0) return 1;
        BOOL is_symlink = S_ISLNK(st.st_mode);
        uid_t me = getuid();
        BOOL is_root_owned = (st.st_uid == 0);
        BOOL is_other_user = (st.st_uid != me && st.st_uid != 0);
        BOOL is_immutable = ((st.st_flags & (UF_IMMUTABLE | SF_IMMUTABLE)) != 0);
#ifdef SF_RESTRICTED
        BOOL is_restricted = ((st.st_flags & SF_RESTRICTED) != 0);
#else
        BOOL is_restricted = NO;
#endif
        char resolved[PATH_MAX];
        NSString *real = realpath(p.fileSystemRepresentation, resolved) ? [NSString stringWithUTF8String:resolved] : p;
        if (!real) real = p;

        NSFileManager *fm = [[NSFileManager alloc] init];
        BOOL is_wrapped = NO;
        NSString *wrappedRoot = nil;
        NSString *plistPath = [p stringByAppendingPathComponent:@"Contents/Info.plist"];
        if (![fm fileExistsAtPath:plistPath]) {
            plistPath = [p stringByAppendingPathComponent:@"WrappedBundle/Info.plist"];
            is_wrapped = [fm fileExistsAtPath:plistPath];
            if (is_wrapped) {
                char inner[PATH_MAX];
                NSString *wb = [p stringByAppendingPathComponent:@"WrappedBundle"];
                if (realpath(wb.fileSystemRepresentation, inner)) wrappedRoot = [NSString stringWithUTF8String:inner];
            }
        }
        NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:plistPath];
        if (![info isKindOfClass:[NSDictionary class]]) {
            return 2;
        }

        NSString *bundleId = [info[@"CFBundleIdentifier"] isKindOfClass:[NSString class]] ? info[@"CFBundleIdentifier"] : @"";
        // Nombre visible de Finder (B1: evita mostrar "Code" en lugar de "Visual Studio Code").
        NSString *displayName = [fm displayNameAtPath:p];
        if ([displayName hasSuffix:@".app"]) {
            displayName = [displayName stringByDeletingPathExtension];
        }
        if (!displayName || displayName.length == 0) {
            displayName = [[p lastPathComponent] stringByDeletingPathExtension];
        }
        NSString *version = [info[@"CFBundleShortVersionString"] isKindOfClass:[NSString class]] ? info[@"CFBundleShortVersionString"] : @"";

        NSString *teamId = @"";
        NSMutableSet<NSString *> *groups = [NSMutableSet set];
        NSMutableSet<NSString *> *extraIds = [NSMutableSet set];
        NSMutableSet<NSString *> *nestedNames = [NSMutableSet set];
        NSString *codeRoot = wrappedRoot ?: real;
        BOOL complete = collect_signing_groups([NSURL fileURLWithPath:codeRoot], groups, &teamId);
        if (is_wrapped && !wrappedRoot) complete = NO;
        // Las apps de Apple nunca tienen restos propuestos; basta con la firma principal.
        if (![bundleId.lowercaseString hasPrefix:@"com.apple."]) {
            NSString *walkRoot = wrappedRoot ?: [real stringByAppendingPathComponent:@"Contents"];
            if (!walk_nested_code(walkRoot, bundleId, groups, &teamId, extraIds, nestedNames)) complete = NO;
        }

        NSString *sysExtDir = [p stringByAppendingPathComponent:@"Contents/Library/SystemExtensions"];
        NSArray<NSString *> *sysExts = [fm contentsOfDirectoryAtPath:sysExtDir error:nil];
        BOOL hasSysExt = (sysExts && sysExts.count > 0);

        NSMutableString *res = [NSMutableString string];
        [res appendFormat:@"id=%@\n", sanitize_kv_value(bundleId)];
        [res appendFormat:@"name=%@\n", sanitize_kv_value(displayName)];
        [res appendFormat:@"version=%@\n", sanitize_kv_value(version)];
        [res appendFormat:@"team=%@\n", sanitize_kv_value(teamId)];
        [res appendFormat:@"real=%@\n", sanitize_kv_value(real)];
        [res appendFormat:@"root=%d\n", is_root_owned ? 1 : 0];
        [res appendFormat:@"other_user=%d\n", is_other_user ? 1 : 0];
        [res appendFormat:@"immutable=%d\n", is_immutable ? 1 : 0];
        [res appendFormat:@"restricted=%d\n", is_restricted ? 1 : 0];
        [res appendFormat:@"symlink=%d\n", is_symlink ? 1 : 0];
        [res appendFormat:@"wrapped=%d\n", is_wrapped ? 1 : 0];
        [res appendFormat:@"sysext=%d\n", hasSysExt ? 1 : 0];
        [res appendFormat:@"incomplete=%d\n", complete ? 0 : 1];
        for (NSString *g in groups) {
            [res appendFormat:@"group=%@\n", sanitize_kv_value(g)];
        }
        for (NSString *eid in extraIds) {
            [res appendFormat:@"extra=%@\n", sanitize_kv_value(eid)];
        }
        for (NSString *n in nestedNames) {
            [res appendFormat:@"nested=%@\n", sanitize_kv_value(n)];
        }
        NSData *data = [res dataUsingEncoding:NSUTF8StringEncoding];
        BOOL truncated = (data.length > cap);
        copy_nsstring(res, out, cap, out_len);
        return truncated ? 3 : 0;
    }
}

// Identificador, nombre visible y ruta real de un paquete, leyendo solo su Info.plist (sin firma).
// Retorna: 0 = ok, 1 = no es un paquete legible.
int32_t macsweep_bundle_identity(
    const uint8_t *path, size_t path_len,
    uint8_t *out, size_t cap, uint64_t *out_len
) {
    if (out_len) *out_len = 0;
    @autoreleasepool {
        NSString *p = nsstring_from_bytes(path, path_len);
        if (!p || ![p hasPrefix:@"/"]) return 1;
        NSDictionary *info = bundle_info_plist(p);
        if (!info) {
            info = [NSDictionary dictionaryWithContentsOfFile:[p stringByAppendingPathComponent:@"WrappedBundle/Info.plist"]];
        }
        NSString *bid = info[@"CFBundleIdentifier"];
        if (![bid isKindOfClass:[NSString class]] || bid.length == 0) return 1;
        NSFileManager *fm = [[NSFileManager alloc] init];
        NSString *name = [fm displayNameAtPath:p];
        if ([name hasSuffix:@".app"]) name = [name stringByDeletingPathExtension];
        char resolved[PATH_MAX];
        NSString *real = realpath(p.fileSystemRepresentation, resolved) ? [NSString stringWithUTF8String:resolved] : p;
        NSString *res = [NSString stringWithFormat:@"id=%@\nname=%@\nreal=%@\n",
                         sanitize_kv_value(bid), sanitize_kv_value(name), sanitize_kv_value(real ?: p)];
        if ([res lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > cap) return 1;
        copy_nsstring(res, out, cap, out_len);
        return 0;
    }
}

// Fecha y hora locales en español para el historial.
int32_t macsweep_format_date(uint64_t seconds, uint8_t *out, size_t cap, uint64_t *out_len) {
    if (out_len) *out_len = 0;
    @autoreleasepool {
        NSDateFormatter *f = [[NSDateFormatter alloc] init];
        f.locale = [NSLocale localeWithLocaleIdentifier:@"es_ES"];
        f.dateFormat = @"d MMM yyyy, HH:mm";
        copy_nsstring([f stringFromDate:[NSDate dateWithTimeIntervalSince1970:(NSTimeInterval)seconds]], out, cap, out_len);
        return 0;
    }
}

// `isTerminated` se actualiza desde el run loop principal; el pid se puede comprobar desde cualquier hilo.
static BOOL app_is_gone(NSRunningApplication *app) {
    if (app.terminated) return YES;
    pid_t pid = app.processIdentifier;
    return pid > 0 && kill(pid, 0) != 0 && errno == ESRCH;
}

// Pide cierre ordenado (`terminate`, sin kill -9) a una app por bundle ID o ruta y espera hasta timeout_ms.
// Retorna: 0 = cerrada (o ya no estaba abierta), 1 = sigue abierta (usuario canceló o timeout).
int32_t macsweep_terminate_app(
    const uint8_t *bundle_id, size_t bid_len,
    const uint8_t *app_path, size_t path_len,
    uint32_t timeout_ms
) {
    @autoreleasepool {
        NSString *bid = nsstring_from_bytes(bundle_id, bid_len);
        NSString *ap = nsstring_from_bytes(app_path, path_len);
        NSString *prefix = (ap && ap.length > 0) ? [ap stringByAppendingString:@"/"] : nil;

        NSArray<NSRunningApplication *> *all = [[NSWorkspace sharedWorkspace] runningApplications];
        NSMutableArray<NSRunningApplication *> *targets = [NSMutableArray array];
        for (NSRunningApplication *app in all) {
            BOOL match = NO;
            if (bid && bid.length > 0 && app.bundleIdentifier && [app.bundleIdentifier caseInsensitiveCompare:bid] == NSOrderedSame) {
                match = YES;
            }
            if (!match && prefix) {
                NSString *bp = app.bundleURL.path;
                NSString *ep = app.executableURL.path;
                if ((bp && ([bp isEqualToString:ap] || [bp hasPrefix:prefix])) ||
                    (ep && [ep hasPrefix:prefix])) {
                    match = YES;
                }
            }
            if (match) {
                [targets addObject:app];
                [app terminate];
            }
        }
        if (targets.count == 0) return 0;

        uint32_t waited = 0;
        while (waited < timeout_ms) {
            BOOL any_alive = NO;
            for (NSRunningApplication *app in targets) {
                if (!app_is_gone(app)) { any_alive = YES; break; }
            }
            if (!any_alive) {
                usleep(500000); // margen para que la lista de apps abiertas se actualice
                return 0;
            }
            usleep(100000); // 100 ms
            waited += 100;
        }
        for (NSRunningApplication *app in targets) {
            if (!app_is_gone(app)) return 1;
        }
        return 0;
    }
}

// Descarga un LaunchAgent de usuario con `launchctl bootout gui/<uid>/<label>` antes de mover su plist.
static int run_launchctl(NSArray<NSString *> *arguments) {
    NSTask *task = [[NSTask alloc] init];
    task.executableURL = [NSURL fileURLWithPath:@"/bin/launchctl"];
    task.arguments = arguments;
    task.standardOutput = [NSFileHandle fileHandleWithNullDevice];
    task.standardError = [NSFileHandle fileHandleWithNullDevice];
    NSError *err = nil;
    if (![task launchAndReturnError:&err]) return -1;
    [task waitUntilExit];
    return task.terminationStatus;
}

int32_t macsweep_bootout_launch_agent(const uint8_t *label, size_t label_len) {
    @autoreleasepool {
        NSString *lbl = nsstring_from_bytes(label, label_len);
        if (!lbl || lbl.length == 0 || [lbl containsString:@"/"]) return 1;
        NSString *target = [NSString stringWithFormat:@"gui/%u/%@", (unsigned)getuid(), lbl];
        int status = run_launchctl(@[@"bootout", target]);
        if (status == 0) return 0;
        // No estar cargado no es un error: `print` falla si launchd no conoce el servicio.
        if (status > 0 && run_launchctl(@[@"print", target]) > 0) return 0;
        return 1;
    }
}

// Lee Label, ejecutable (Program o ProgramArguments[0]) y todos los argumentos de un plist de
// LaunchAgent/LaunchDaemon. Retorna: 0 = ok, 1 = ilegible, 3 = truncado.
int32_t macsweep_read_launch_agent(
    const uint8_t *path, size_t path_len,
    uint8_t *out, size_t cap, uint64_t *out_len
) {
    if (out_len) *out_len = 0;
    @autoreleasepool {
        NSString *p = nsstring_from_bytes(path, path_len);
        if (!p || ![p hasPrefix:@"/"]) return 1;
        NSDictionary *dict = [NSDictionary dictionaryWithContentsOfFile:p];
        if (![dict isKindOfClass:[NSDictionary class]]) return 1;
        NSString *label = [dict[@"Label"] isKindOfClass:[NSString class]] ? dict[@"Label"] : @"";
        NSString *prog = [dict[@"Program"] isKindOfClass:[NSString class]] ? dict[@"Program"] : @"";
        NSArray *args = [dict[@"ProgramArguments"] isKindOfClass:[NSArray class]] ? dict[@"ProgramArguments"] : @[];
        if (prog.length == 0 && args.count > 0 && [args[0] isKindOfClass:[NSString class]]) {
            prog = args[0];
        }
        NSMutableString *res = [NSMutableString string];
        [res appendFormat:@"label=%@\n", sanitize_kv_value(label)];
        [res appendFormat:@"program=%@\n", sanitize_kv_value(prog)];
        for (NSUInteger i = 1; i < args.count; i++) {
            if ([args[i] isKindOfClass:[NSString class]]) {
                [res appendFormat:@"arg=%@\n", sanitize_kv_value(args[i])];
            }
        }
        NSData *data = [res dataUsingEncoding:NSUTF8StringEncoding];
        BOOL truncated = (data.length > cap);
        copy_nsstring(res, out, cap, out_len);
        return truncated ? 3 : 0;
    }
}

// Guarda píxeles BGRA como PNG (solo para `--render`, con datos de ejemplo).
int32_t macsweep_write_png(const uint8_t *path, size_t path_len, const uint8_t *pixels, size_t len,
                           uint32_t width, uint32_t height) {
    @autoreleasepool {
        NSString *p = nsstring_from_bytes(path, path_len);
        if (!p || width == 0 || height == 0 || len < (size_t)width * (size_t)height * 4) return 1;
        CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        CGContextRef ctx = CGBitmapContextCreate((void *)pixels, width, height, 8, (size_t)width * 4, space,
                                                 (CGBitmapInfo)kCGImageAlphaNoneSkipFirst | kCGBitmapByteOrder32Little);
        CGColorSpaceRelease(space);
        if (!ctx) return 1;
        CGImageRef image = CGBitmapContextCreateImage(ctx);
        CGContextRelease(ctx);
        if (!image) return 1;
        NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithCGImage:image];
        CGImageRelease(image);
        NSData *png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
        return [png writeToFile:p atomically:YES] ? 0 : 1;
    }
}
