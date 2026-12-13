#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#include <dlfcn.h>
#include <objc/runtime.h>
#import "../LiveContainer/utils.h"


// MARK: - Bundle path redirection for sideloaded tweaks
// Tweaks built for jailbreak look up their resources at absolute paths such
// as /Library/Application Support/<Name>.bundle or /var/jb/Library/... .
// Inside LiveContainer those live under the tweaks folder, so map the
// jailbreak prefixes onto it. No substrate is copied into guest apps.
static NSString *LCTweaksRootPath = nil;
static NSString *LCAppTweakFolderPath = nil;

static NSString *LCRedirectBundlePath(NSString *path) {
    if (!path || ![path hasPrefix:@"/"]) return path;
    NSString *rel = nil;
    if ([path hasPrefix:@"/var/jb/"]) {
        rel = [path substringFromIndex:7];
    } else if ([path hasPrefix:@"/Library/"]) {
        rel = [path substringFromIndex:1];
    } else {
        return path;
    }
    NSString *base = rel.lastPathComponent;
    NSMutableArray<NSString *> *roots = [NSMutableArray array];
    if (LCAppTweakFolderPath) [roots addObject:LCAppTweakFolderPath];
    if (LCTweaksRootPath && ![roots containsObject:LCTweaksRootPath]) [roots addObject:LCTweaksRootPath];
    for (NSString *root in roots) {
        NSString *cand = [root stringByAppendingPathComponent:base];
        if ([NSFileManager.defaultManager fileExistsAtPath:cand]) return cand;
    }
    // Deeper layouts: Tweaks/<folder>/<package>/<name>.bundle
    for (NSString *root in roots) {
        NSDirectoryEnumerator *en = [NSFileManager.defaultManager enumeratorAtPath:root];
        for (NSString *rel in en) {
            if (en.level > 3) { [en skipDescendants]; continue; }
            if ([rel.lastPathComponent isEqualToString:base]) {
                return [root stringByAppendingPathComponent:rel];
            }
        }
    }
    return path;
}

static NSString *LCFindTweakResource(NSString *filename) {
    NSMutableArray<NSString *> *roots = [NSMutableArray array];
    if (LCAppTweakFolderPath) [roots addObject:LCAppTweakFolderPath];
    if (LCTweaksRootPath && ![roots containsObject:LCTweaksRootPath]) [roots addObject:LCTweaksRootPath];
    for (NSString *root in roots) {
        NSString *cand = [root stringByAppendingPathComponent:filename];
        if ([NSFileManager.defaultManager fileExistsAtPath:cand]) return cand;
    }
    for (NSString *root in roots) {
        NSArray<NSString *> *entries = [NSFileManager.defaultManager contentsOfDirectoryAtPath:root error:nil];
        for (NSString *entry in entries) {
            if ([entry hasSuffix:@".bundle"] || [entry hasSuffix:@".framework"]) {
                NSString *cand = [[root stringByAppendingPathComponent:entry] stringByAppendingPathComponent:filename];
                if ([NSFileManager.defaultManager fileExistsAtPath:cand]) return cand;
            }
        }
    }
    return nil;
}

@interface NSFileManager (LCTweakFileRedirect)
- (BOOL)lc_fileExistsAtPath:(NSString *)path;
- (NSArray<NSString *> *)lc_contentsOfDirectoryAtPath:(NSString *)path error:(NSError **)error;
@end

@interface NSBundle (LCTweakBundleRedirect)
+ (instancetype)lc_bundleWithPath:(NSString *)path;
- (instancetype)lc_initWithPath:(NSString *)path;
- (NSURL *)lc_URLForResource:(NSString *)name withExtension:(NSString *)ext;
- (NSString *)lc_pathForResource:(NSString *)name ofType:(NSString *)ext;
@end

@implementation NSBundle (LCTweakBundleRedirect)
+ (instancetype)lc_bundleWithPath:(NSString *)path {
    return [self lc_bundleWithPath:LCRedirectBundlePath(path)];
}
- (instancetype)lc_initWithPath:(NSString *)path {
    return [self lc_initWithPath:LCRedirectBundlePath(path)];
}
- (NSURL *)lc_URLForResource:(NSString *)name withExtension:(NSString *)ext {
    NSURL *result = [self lc_URLForResource:name withExtension:ext];
    if (result) return result;
    NSString *filename = ext.length ? [NSString stringWithFormat:@"%@.%@", name, ext] : name;
    NSString *found = LCFindTweakResource(filename);
    return found ? [NSURL fileURLWithPath:found] : nil;
}
- (NSString *)lc_pathForResource:(NSString *)name ofType:(NSString *)ext {
    NSString *result = [self lc_pathForResource:name ofType:ext];
    if (result) return result;
    NSString *filename = ext.length ? [NSString stringWithFormat:@"%@.%@", name, ext] : name;
    return LCFindTweakResource(filename);
}
@end


@implementation NSFileManager (LCTweakFileRedirect)
- (BOOL)lc_fileExistsAtPath:(NSString *)path {
    NSString *mapped = LCRedirectBundlePath(path);
    if (![mapped isEqualToString:path] && [self lc_fileExistsAtPath:mapped]) {
        return YES;
    }
    return [self lc_fileExistsAtPath:path];
}
- (NSArray<NSString *> *)lc_contentsOfDirectoryAtPath:(NSString *)path error:(NSError **)error {
    NSArray *result = [self lc_contentsOfDirectoryAtPath:path error:error];
    if (result) return result;
    NSString *mapped = LCRedirectBundlePath(path);
    if (![mapped isEqualToString:path]) {
        return [self lc_contentsOfDirectoryAtPath:mapped error:error];
    }
    return result;
}
@end

static void LCInstallBundleRedirector(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        Class cls = NSBundle.class;
        Method a = class_getClassMethod(cls, @selector(bundleWithPath:));
        Method b = class_getClassMethod(cls, @selector(lc_bundleWithPath:));
        if (a && b) method_exchangeImplementations(a, b);

        Method c = class_getInstanceMethod(cls, @selector(initWithPath:));
        Method d = class_getInstanceMethod(cls, @selector(lc_initWithPath:));
        if (c && d) method_exchangeImplementations(c, d);

        Method e = class_getInstanceMethod(cls, @selector(URLForResource:withExtension:));
        Method f = class_getInstanceMethod(cls, @selector(lc_URLForResource:withExtension:));
        if (e && f) method_exchangeImplementations(e, f);

        Method g = class_getInstanceMethod(cls, @selector(pathForResource:ofType:));
        Method h = class_getInstanceMethod(cls, @selector(lc_pathForResource:ofType:));
        if (g && h) method_exchangeImplementations(g, h);

        Class fmCls = NSFileManager.class;
        Method i1 = class_getInstanceMethod(fmCls, @selector(fileExistsAtPath:));
        Method i2 = class_getInstanceMethod(fmCls, @selector(lc_fileExistsAtPath:));
        if (i1 && i2) method_exchangeImplementations(i1, i2);

        Method j1 = class_getInstanceMethod(fmCls, @selector(contentsOfDirectoryAtPath:error:));
        Method j2 = class_getInstanceMethod(fmCls, @selector(lc_contentsOfDirectoryAtPath:error:));
        if (j1 && j2) method_exchangeImplementations(j1, j2);
    });
}

static NSString *loadTweakAtURL(NSURL *url) {
    NSString *tweakPath = url.path;
    NSString *tweak = tweakPath.lastPathComponent;
    if (![tweakPath hasSuffix:@".dylib"] && ![tweakPath hasSuffix:@".framework"]) {
        return nil;
    }
    if ([tweakPath hasSuffix:@".framework"]) {
        NSURL* infoPlistURL = [url URLByAppendingPathComponent:@"Info.plist"];
        NSDictionary* infoDict = [NSDictionary dictionaryWithContentsOfURL:infoPlistURL];
        NSString* binary = infoDict[@"CFBundleExecutable"];
        if(!binary || ![binary isKindOfClass:NSString.class]) {
            return [NSString stringWithFormat:@"Unable to load %@: Unable to read Info.Plist", tweak];
        }
        tweakPath = [[url URLByAppendingPathComponent:binary] path];
    }
    
    void *handle = dlopen(tweakPath.UTF8String, RTLD_LAZY | RTLD_GLOBAL);
    const char *error = dlerror();
    if (handle) {
        NSLog(@"Loaded tweak %@", tweak);
        return nil;
    } else if (error) {
        NSLog(@"Error: %s", error);
        return @(error);
    } else {
        NSLog(@"Error: dlopen(%@): Unknown error because dlerror() returns NULL", tweak);
        return [NSString stringWithFormat:@"dlopen(%@): unknown error, handle is NULL", tweakPath];
    }
}

static void loadTweaksRecursively(NSURL *folderURL, NSMutableArray *errors) {
    NSArray<NSURL *> *items = [NSFileManager.defaultManager contentsOfDirectoryAtURL:folderURL includingPropertiesForKeys:@[NSURLIsDirectoryKey] options:0 error:nil];
    for (NSURL *fileURL in items) {
        NSString *name = fileURL.lastPathComponent;
        if ([name hasSuffix:@".disabled"]) {
            NSLog(@"Skipping disabled tweak %@", name);
            continue;
        }
        NSNumber *isDirectory = nil;
        [fileURL getResourceValue:&isDirectory forKey:NSURLIsDirectoryKey error:nil];
        // a .framework is a directory but loads as a single tweak
        if (isDirectory.boolValue && ![name hasSuffix:@".framework"]) {
            loadTweaksRecursively(fileURL, errors);
        } else {
            NSString *error = loadTweakAtURL(fileURL);
            if (error) {
                [errors addObject:error];
            }
        }
    }
}

static void showDlerrAlert(NSString *error) {
    UIWindow *window = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Failed to load tweaks" message:error preferredStyle:UIAlertControllerStyleAlert];
    UIAlertAction* okAction = [UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:^(UIAlertAction * action) {
        window.windowScene = nil;
    }];
    [alert addAction:okAction];
    UIAlertAction* cancelAction = [UIAlertAction actionWithTitle:@"Copy" style:UIAlertActionStyleCancel handler:^(UIAlertAction * action) {
        UIPasteboard.generalPasteboard.string = error;
        window.windowScene = nil;
    }];
    [alert addAction:cancelAction];
    window.rootViewController = [UIViewController new];
    window.windowLevel = 1000;
    window.windowScene = (id)UIApplication.sharedApplication.connectedScenes.anyObject;
    [window makeKeyAndVisible];
    [window.rootViewController presentViewController:alert animated:YES completion:nil];
    objc_setAssociatedObject(alert, @"window", window, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

 __attribute__((constructor))
static void TweakLoaderConstructor() {
    const char *tweakFolderC = getenv("LC_GLOBAL_TWEAKS_FOLDER");
    NSString *globalTweakFolder = @(tweakFolderC);
    unsetenv("LC_GLOBAL_TWEAKS_FOLDER");
    
    if([NSUserDefaults.guestAppInfo[@"dontInjectTweakLoader"] boolValue]) {
        // don't load any tweak since tweakloader is loaded after all initializers
        NSLog(@"Skip loading tweaks");
        return;
    }
    
    NSMutableArray *errors = [NSMutableArray new];
    
    NSArray<NSURL *> *globalTweaks = [NSFileManager.defaultManager contentsOfDirectoryAtURL:[NSURL fileURLWithPath:globalTweakFolder]
    includingPropertiesForKeys:@[] options:0 error:nil];
    NSString *tweakFolderName = NSUserDefaults.guestAppInfo[@"LCTweakFolder"];
    
    LCTweaksRootPath = globalTweakFolder;
    LCAppTweakFolderPath = tweakFolderName.length ? [globalTweakFolder stringByAppendingPathComponent:tweakFolderName] : globalTweakFolder;
    LCInstallBundleRedirector();

    if([globalTweaks count] <= 1 && tweakFolderName.length == 0) {
        // nothing to load
        return;
    }

    // Load CydiaSubstrate
    const char *lcMainBundlePath;
    if(NSUserDefaults.isLiveProcess) {
        lcMainBundlePath = NSUserDefaults.lcMainBundle.bundlePath.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent.fileSystemRepresentation;
    } else {
        lcMainBundlePath = NSUserDefaults.lcMainBundle.bundlePath.fileSystemRepresentation;
    }
    char substratePath[PATH_MAX];
    snprintf(substratePath, sizeof(substratePath), "%s/Frameworks/CydiaSubstrate.framework/CydiaSubstrate", lcMainBundlePath);
    dlopen(substratePath, RTLD_LAZY | RTLD_GLOBAL);
    const char *substrateError = dlerror();
    if (substrateError) {
        [errors addObject:@(substrateError)];
    }

    // Load global tweaks only when this app has no selected folder.
    // With a selected folder, injection is exactly: the preloaded
    // substrate, this loader, and the selected folder (recursively,
    // including its subfolders) -- never the global root contents.
    if (tweakFolderName.length == 0) {
        NSLog(@"Loading tweaks from the global folder");

        for (NSURL *fileURL in globalTweaks) {
            NSString *name = fileURL.lastPathComponent;
            if ([name isEqualToString:@"TweakLoader.dylib"]) {
                // skip loading myself
                continue;
            }
            if ([name isEqualToString:@"CydiaSubstrate.framework"]) {
                // already preloaded above from the LiveContainer bundle
                continue;
            }
            if ([name hasSuffix:@".disabled"]) {
                NSLog(@"Skipping disabled global tweak %@", name);
                continue;
            }
            NSNumber *isDir = nil;
            [fileURL getResourceValue:&isDir forKey:NSURLIsDirectoryKey error:nil];
            if (isDir.boolValue && ![name hasSuffix:@".framework"]) {
                // Profile/package folders under the global root belong to
                // the apps that select them, never to every guest app.
                continue;
            }
            NSString *error = loadTweakAtURL(fileURL);
            if (error) {
                [errors addObject:error];
            }
        }
    }

    // Load selected tweak folder, recursively
    if (tweakFolderName.length > 0) {
        NSLog(@"Loading tweaks from the selected folder");
        NSString *tweakFolder = [globalTweakFolder stringByAppendingPathComponent:tweakFolderName];
        loadTweaksRecursively([NSURL fileURLWithPath:tweakFolder], errors);
    }

    if (errors.count > 0) {
        dispatch_async(dispatch_get_main_queue(), ^{
            NSString *error = [errors componentsJoinedByString:@"\n"];
            showDlerrAlert(error);
        });
    }
}
