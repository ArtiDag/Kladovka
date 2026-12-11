#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>
#include <libproc.h>
#include <limits.h>
#include <math.h>
#include <unistd.h>
#include "MediaRemoteBridge.h"

typedef void (*MRGetInfoFn)(dispatch_queue_t, void (^)(CFDictionaryRef));
// Locally verified against the global wrapper: app, origin, includeArtwork,
// reply queue, completion. Per-app reads must not fall back to global metadata.
typedef void (*MRGetInfoForAppFn)(CFStringRef, void *, Boolean, dispatch_queue_t, void (^)(CFDictionaryRef));
typedef void (*MRIsPlayingFn)(dispatch_queue_t, void (^)(Boolean));
typedef void (*MRRegisterFn)(dispatch_queue_t);
typedef Boolean (*MRSendFn)(unsigned int, CFDictionaryRef);
typedef void (*MRSetElapsedFn)(double);
typedef void (*MRGetPIDFn)(dispatch_queue_t, void (^)(int));

static MRGetInfoFn mrGetInfo;
static MRGetInfoForAppFn mrGetInfoForApp;
static NSString *targetBundle;
static MRIsPlayingFn mrIsPlaying;
static MRRegisterFn mrRegister;
static MRSendFn mrSend;
static MRSetElapsedFn mrSetElapsed;
static MRGetPIDFn mrGetPID;
static NSData *lastArtwork;
static NSString *lastTitle;
static NSString *lastArtist;
static int lastPID;
static BOOL emitInFlight;
static BOOL emitPending;
static unsigned long long emitSequence;
static unsigned long long emitRequest;
static dispatch_source_t refreshTimer;
static dispatch_source_t refreshSignal;

static BOOL nh_load(void) {
    static BOOL loaded = NO;
    if (loaded) return mrGetInfo != NULL;
    loaded = YES;
    void *h = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW);
    if (!h) return NO;
    mrGetInfo = (MRGetInfoFn)dlsym(h, "MRMediaRemoteGetNowPlayingInfo");
    mrGetInfoForApp = (MRGetInfoForAppFn)dlsym(h, "MRMediaRemoteGetNowPlayingInfoForApp");
    mrIsPlaying = (MRIsPlayingFn)dlsym(h, "MRMediaRemoteGetNowPlayingApplicationIsPlaying");
    mrRegister = (MRRegisterFn)dlsym(h, "MRMediaRemoteRegisterForNowPlayingNotifications");
    mrSend = (MRSendFn)dlsym(h, "MRMediaRemoteSendCommand");
    mrSetElapsed = (MRSetElapsedFn)dlsym(h, "MRMediaRemoteSetElapsedTime");
    mrGetPID = (MRGetPIDFn)dlsym(h, "MRMediaRemoteGetNowPlayingApplicationPID");
    return mrGetInfo != NULL;
}

static void nh_write(NSDictionary *obj) {
    NSData *json = [NSJSONSerialization dataWithJSONObject:obj options:0 error:nil];
    if (!json) return;
    fwrite(json.bytes, 1, json.length, stdout);
    fputc('\n', stdout);
    fflush(stdout);
}

static void nh_copyString(NSDictionary *d, NSString *key, NSMutableDictionary *out, NSString *outKey) {
    id v = d[key];
    if ([v isKindOfClass:[NSString class]]) out[outKey] = v;
}

static void nh_copyNumber(NSDictionary *d, NSString *key, NSMutableDictionary *out, NSString *outKey) {
    id v = d[key];
    if ([v isKindOfClass:[NSNumber class]]) out[outKey] = v;
}

static void nh_emit(void);

// Every metadata/PID/playing chain completes before the next one starts. The
// artwork cache and the payload carrying it therefore have the same ordering.
static BOOL nh_currentRequest(unsigned long long request) {
    return emitInFlight && emitRequest == request;
}

static void nh_finish(NSMutableDictionary *out, unsigned long long request) {
    if (!nh_currentRequest(request)) return;
    out[@"sequence"] = @(++emitSequence);
    nh_write(out);
    emitInFlight = NO;
    if (emitPending) {
        emitPending = NO;
        dispatch_async(dispatch_get_main_queue(), ^{ nh_emit(); });
    }
}

static NSString *nh_nonemptyString(id value) {
    return [value isKindOfClass:[NSString class]] && [(NSString *)value length] > 0 ? value : nil;
}

static void nh_copyArtwork(NSDictionary *d, NSMutableDictionary *out) {
    NSString *title = nh_nonemptyString(out[@"title"]);
    NSString *artist = nh_nonemptyString(out[@"artist"]);
    int pid = [out[@"pid"] intValue];
    // Browser ContentItemIdentifier may rotate every elapsed-time update.
    // It cannot invalidate a known cover without a real title/artist/source change.
    BOOL changed = (lastPID > 0 && pid > 0 && lastPID != pid)
        || (lastTitle && title && ![lastTitle isEqualToString:title])
        || (lastArtist && artist && ![lastArtist isEqualToString:artist]);
    if (changed) {
        lastArtwork = nil;
        lastTitle = nil; lastArtist = nil; lastPID = 0;
    }
    if (title) lastTitle = [title copy];
    if (artist) lastArtist = [artist copy];
    if (pid > 0) lastPID = pid;

    id art = d[@"kMRMediaRemoteNowPlayingInfoArtworkData"];
    if ([art isKindOfClass:[NSData class]] && [(NSData *)art length] > 0) {
        if (lastArtwork && [lastArtwork isEqualToData:art]) {
            out[@"artworkUnchanged"] = @YES;
        } else {
            lastArtwork = [art copy];
            out[@"artwork"] = [(NSData *)art base64EncodedStringWithOptions:0];
        }
    } else if (lastArtwork) {
        // Metadata often omits artwork during playback/elapsed updates. An
        // omission is not an instruction to erase this track's cached image.
        out[@"artworkUnchanged"] = @YES;
    }
}

static void nh_emit(void) {
    if (emitInFlight) { emitPending = YES; return; }
    emitInFlight = YES;
    unsigned long long request = ++emitRequest;
    // A failed private-framework callback must not stall the stream forever.
    // The token also prevents a timed-out callback from publishing later.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 4 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (!nh_currentRequest(request)) return;
        emitInFlight = NO;
        emitPending = NO;
        nh_emit();
    });
    void (^receive)(CFDictionaryRef) = ^(CFDictionaryRef info) {
        if (!nh_currentRequest(request)) return;
        NSDictionary *d = (__bridge NSDictionary *)info;
        if (d == nil || d.count == 0) {
            // Keep the identity cache through a transient empty response. The
            // client confirms an empty state after its short grace period.
            nh_finish([@{@"empty": @YES} mutableCopy], request);
            return;
        }
        NSMutableDictionary *out = [NSMutableDictionary dictionary];
        if (targetBundle) out[@"sourceBundleID"] = targetBundle;
        nh_copyString(d, @"kMRMediaRemoteNowPlayingInfoTitle", out, @"title");
        nh_copyString(d, @"kMRMediaRemoteNowPlayingInfoArtist", out, @"artist");
        nh_copyString(d, @"kMRMediaRemoteNowPlayingInfoAlbum", out, @"album");
        nh_copyNumber(d, @"kMRMediaRemoteNowPlayingInfoDuration", out, @"duration");
        nh_copyNumber(d, @"kMRMediaRemoteNowPlayingInfoElapsedTime", out, @"elapsed");
        nh_copyNumber(d, @"kMRMediaRemoteNowPlayingInfoPlaybackRate", out, @"rate");
        for (NSString *key in @[@"kMRMediaRemoteNowPlayingInfoContentItemIdentifier",
                                @"kMRMediaRemoteNowPlayingInfoUniqueIdentifier"]) {
            id value = d[key];
            NSString *identifier = nh_nonemptyString(value);
            if (!identifier && [value isKindOfClass:[NSNumber class]]) identifier = [value stringValue];
            if (identifier) { out[@"trackID"] = identifier; break; }
        }
        id ts = d[@"kMRMediaRemoteNowPlayingInfoTimestamp"];
        if ([ts isKindOfClass:[NSDate class]]) out[@"timestamp"] = @([(NSDate *)ts timeIntervalSince1970]);

        // Resolve the source before deciding whether cached artwork belongs to
        // this snapshot. Publish only after all asynchronous fields are ready.
        void (^publish)(void) = ^{
            if (!nh_currentRequest(request)) return;
            nh_copyArtwork(d, out);
            nh_finish(out, request);
        };
        void (^finish)(void) = ^{
            if (!nh_currentRequest(request)) return;
            if (targetBundle) {
                // Global playback state belongs to whichever app macOS selected,
                // not necessarily the fixed source. Preserve missing rate fields.
                NSNumber *rate = out[@"rate"];
                if (rate) out[@"playing"] = @([rate doubleValue] > 0);
                publish();
            } else if (mrIsPlaying) {
                mrIsPlaying(dispatch_get_main_queue(), ^(Boolean playing) {
                    if (!nh_currentRequest(request)) return;
                    out[@"playing"] = playing ? @YES : @NO;
                    publish();
                });
            } else {
                publish();
            }
        };
        if (targetBundle) {
            finish();
        } else if (mrGetPID) {
            mrGetPID(dispatch_get_main_queue(), ^(int pid) {
                if (!nh_currentRequest(request)) return;
                if (pid > 0) out[@"pid"] = @(pid);
                finish();
            });
        } else {
            finish();
        }
    };
    if (targetBundle) {
        if (mrGetInfoForApp) mrGetInfoForApp((__bridge CFStringRef)targetBundle, NULL, true, dispatch_get_main_queue(), receive);
        else nh_finish([@{@"empty": @YES} mutableCopy], request);
    } else {
        mrGetInfo(dispatch_get_main_queue(), receive);
    }
}

void notchhub_stream(void) {
    // A refresh request must never terminate the stream, including during
    // startup before the dispatch source is installed.
    signal(SIGUSR1, SIG_IGN);
    if (!nh_load()) {
        fprintf(stderr, "MediaRemote unavailable\n");
        exit(1);
    }
    const char *selected = getenv("NOTCHHUB_TARGET_BUNDLE");
    if (selected && selected[0]) targetBundle = [NSString stringWithUTF8String:selected];
    if (mrRegister) mrRegister(dispatch_get_main_queue());

    NSArray *names = @[
        @"kMRMediaRemoteNowPlayingInfoDidChangeNotification",
        @"kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification",
        @"kMRMediaRemoteNowPlayingApplicationDidChangeNotification"
    ];
    for (NSString *n in names) {
        [[NSNotificationCenter defaultCenter] addObserverForName:n object:nil
                                                           queue:[NSOperationQueue mainQueue]
                                                      usingBlock:^(NSNotification *note) { nh_emit(); }];
    }

    // Подстраховка: раз в 15 с. Если приложение закрылось, запись в pipe убьёт процесс (SIGPIPE).
    refreshTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    // Fixed-source changes may not be announced as the global active player.
    uint64_t interval = (targetBundle ? 2 : 15) * NSEC_PER_SEC;
    dispatch_source_set_timer(refreshTimer, dispatch_time(DISPATCH_TIME_NOW, interval), interval, NSEC_PER_SEC / 4);
    dispatch_source_set_event_handler(refreshTimer, ^{ nh_emit(); });
    dispatch_resume(refreshTimer);

    // Keep the process and its decoded-artwork protocol cache alive after a
    // playback command. Dispatch delivers the signal on the same queue as the
    // existing serialized/coalesced metadata requests.
    refreshSignal = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, SIGUSR1, 0, dispatch_get_main_queue());
    if (!refreshSignal) {
        fprintf(stderr, "MediaRemote refresh unavailable\n");
        exit(1);
    }
    dispatch_source_set_event_handler(refreshSignal, ^{ nh_emit(); });
    dispatch_resume(refreshSignal);

    nh_emit();
    CFRunLoopRun();
}

void notchhub_command(void) {
    if (!nh_load()) exit(1);
    const char *selected = getenv("NOTCHHUB_TARGET_BUNDLE");
    if (selected && selected[0]) exit(5); // Fixed-source controls use app-specific AX inside Kladovka, never global MediaRemote.
    const char *c = getenv("NOTCHHUB_CMD");
    if (!c) exit(2);
    if (strncmp(c, "seek:", 5) == 0) {
        if (!mrSetElapsed) exit(3);
        mrSetElapsed(atof(c + 5));
    } else {
        if (!mrSend) exit(3);
        if (!mrSend((unsigned int)atoi(c), NULL)) exit(4);
    }
    // даём XPC-сообщению уйти
    CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.15, false);
}

// MediaRemote's supposedly app/player-scoped command functions redirect to the
// global player on current macOS. This is deliberately a GLOBAL command, gated
// by a fresh owner query. There is no atomic query-and-send API: ownership can
// still change between that callback and dispatch, as with a media-key press.
static BOOL nh_ownedIdentity(pid_t pid, NSString *bundleID) {
    if (pid <= 0 || bundleID.length == 0) return NO;
    char executable[PROC_PIDPATHINFO_MAXSIZE] = {0};
    if (proc_pidpath(pid, executable, sizeof(executable)) <= 0) return NO;
    NSString *path = [[NSString stringWithUTF8String:executable] stringByDeletingLastPathComponent];
    while (path.length > 1) {
        if ([path.pathExtension isEqualToString:@"app"])
            return [[[NSBundle bundleWithPath:path] bundleIdentifier] isEqualToString:bundleID];
        path = path.stringByDeletingLastPathComponent;
    }
    return NO;
}

void notchhub_owned_command(void) {
    if (!nh_load() || !mrGetPID || !mrSend) exit(3);
    const char *rawBundle = getenv("NOTCHHUB_TARGET_BUNDLE");
    const char *rawPID = getenv("NOTCHHUB_EXPECTED_PID");
    const char *rawCommand = getenv("NOTCHHUB_CMD");
    if (!rawBundle || !rawPID || !rawCommand) exit(5);
    NSString *bundleID = [NSString stringWithUTF8String:rawBundle];
    char *end = NULL;
    errno = 0;
    long parsedPID = strtol(rawPID, &end, 10);
    if (errno || !end || *end || parsedPID <= 0 || parsedPID > INT_MAX) exit(5);
    pid_t expectedPID = (pid_t)parsedPID;
    unsigned int command;
    NSMutableDictionary *options = [NSMutableDictionary dictionary];
    if (strncmp(rawCommand, "seek:", 5) == 0) {
        errno = 0;
        double seconds = strtod(rawCommand + 5, &end);
        if (errno || !end || end == rawCommand + 5 || *end || !isfinite(seconds) || seconds < 0) exit(5);
        void *handle = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW);
        CFStringRef *position = handle ? dlsym(handle, "kMRMediaRemoteOptionPlaybackPosition") : NULL;
        if (!position || !*position) exit(3);
        command = 24;
        options[(__bridge NSString *)*position] = @(seconds);
    } else if (strcmp(rawCommand, "0") == 0) command = 0;
    else if (strcmp(rawCommand, "1") == 0) command = 1;
    else if (strcmp(rawCommand, "2") == 0) command = 2;
    else if (strcmp(rawCommand, "4") == 0) command = 4;
    else if (strcmp(rawCommand, "5") == 0) command = 5;
    else exit(5);
    void *handle = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW);
    CFStringRef *noLaunch = handle ? dlsym(handle, "kMRMediaRemoteOptionDisableImplicitAppLaunchBehaviors") : NULL;
    if (noLaunch && *noLaunch) options[(__bridge NSString *)*noLaunch] = @YES;
    if (!nh_ownedIdentity(expectedPID, bundleID)) exit(6);

    // The parent can cancel a changed source before allowing any commit. Read
    // stdin off the main queue so MediaRemote's asynchronous callback can run.
    __block BOOL committed = NO;
    __block BOOL dispatched = NO;
    dispatch_source_t input = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, STDIN_FILENO, 0, dispatch_get_main_queue());
    if (!input) exit(3);
    dispatch_source_set_event_handler(input, ^{
        char bytes[32] = {0};
        ssize_t count = read(STDIN_FILENO, bytes, sizeof(bytes));
        if (count != 7 || memcmp(bytes, "commit\n", 7) != 0 || committed) exit(9);
        committed = YES;
        dispatch_source_cancel(input);
        mrGetPID(dispatch_get_main_queue(), ^(int actualPID) {
            if (actualPID <= 0) exit(3);
            if (actualPID != expectedPID || !nh_ownedIdentity(expectedPID, bundleID)) exit(6);
            dispatched = YES;
            if (!mrSend(command, options.count ? (__bridge CFDictionaryRef)options : NULL)) exit(4);
            // An accepted dispatch is not a playback acknowledgement. Swift
            // still requires fresh metadata from the selected application.
            // Return from the main-queue owner callback before waiting: a
            // nested CFRunLoop here does not drain queued dispatch work and
            // can terminate Perl before MediaRemote actually sends its XPC.
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 300 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ exit(0); });
        });
    });
    dispatch_resume(input);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ exit(dispatched ? 8 : 7); });
    nh_write(@{@"phase": @"ready"});
    CFRunLoopRun();
}
