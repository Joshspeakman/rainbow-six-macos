// The crash log's text: nothing personal survives, the report says where the game stopped, the issue link fits, the
// folder keeps the newest 20, and the launcher option is on unless turned off.
//   clang -fobjc-arc -framework AppKit recomp/tests/crash_log_test.m -o <dir>/crash_log_test && <dir>/crash_log_test
// CRASHLOG_TEST_DIR=<dir> puts its files there (default: the temporary folder); CRASHLOG_SHOT=<png> draws the window.
#define CRASHLOG_GAME @"Test Game"
#define CRASHLOG_REPO @"owner/test-game"
#define CRASHLOG_OPTIONS @[@"resolution", @"frameRate"]
#define CRASHLOG_NO_HOST
#include "../host/crash_log.m"

static int fails;
#define CHECK(c) do { if (!(c)) { fprintf(stderr, "FAIL %s:%d: %s\n", __FILE__, __LINE__, #c); fails++; } } while (0)

int main(void)
{
    @autoreleasepool {
        {   /* CRASHLOG_PRIVATE: the servers the launcher gave the game (a relay, a lobby) never reach a report */
            setenv("CRASHLOG_PRIVATE", "myrelay.example.net:2346\nmyrelay.example.net\nhttps://lobby.example.org\nlobby.example.org", 1);
            NSString *t = crashlog_scrub(@"relay: can't reach the relay myrelay.example.net:2346\nlobby lobby.example.org said no\nMYRELAY.EXAMPLE.NET");
            CHECK(![t.lowercaseString containsString:@"example.net"] && ![t containsString:@"example.org"] && [t containsString:@"(server)"]);
            unsetenv("CRASHLOG_PRIVATE");
        }
        /* invented values stand in for the player's: home, account, full name, computer name */
        NSString *t = crashlog_scrub_as(@"open /Users/mpatel/Games/X/game-files/a.dat by mpatel (Mira Patel) on Miras-MacBook-Pro.local / Miras-MacBook-Pro\n"
                                        "join 192.168.1.20:2300 and 10.0.0.7, local 127.0.0.1; drive /Volumes/Mira's Disk/Games/x; mail mira@example.com\n"
                                        "en0 a4:83:e7:12:34:56 id 1B4E28BA-2FA1-11D2-883F-0016D3CCA427; other /Users/guest/x; metal mpatelx",
                                        @"/Users/mpatel", @"mpatel", @"Mira Patel", @"Miras-MacBook-Pro.local");
        for (NSString *bad in @[@"mpatel ", @"/Users/mpatel", @"Mira Patel", @"Miras-MacBook", @"192.168.1.20", @"10.0.0.7", @"Mira's Disk", @"mira@example.com",
                                @"a4:83:e7", @"1B4E28BA", @"/Users/guest"]) {
            if ([t containsString:bad]) { fprintf(stderr, "FAIL: \"%s\" survived:\n%s\n", bad.UTF8String, t.UTF8String); fails++; }
        }
        CHECK([t containsString:@"~/Games/X/game-files/a.dat"] && [t containsString:@"127.0.0.1"] && [t containsString:@"mpatelx"]);   /* whole words only */
        CHECK([crashlog_scrub_as(@"al and metal", @"/Users/al", @"al", @"", @"") isEqualToString:@"user and metal"]);   /* a short name, not inside words */

        /* a runtime report as crash.c writes it, with the real home and account in it: none of it reaches the text */
        NSString *home = NSHomeDirectory(), *me = NSUserName();
        NSString *full = [NSString stringWithFormat:@"Native - crash report\n2026-01-01 10:00:00 PST\n\nWHAT HAPPENED\n  The game's code stopped: access violation.\n"
            "  where: x86 0040a0b0 (Game.exe, in function 0040a000 +0xb0)\n  12 s after launch; 700 frames presented\n\nSYSTEM\n  build x; settings: DS_LOG_FILE=%@/Games/T/t.log\n\n"
            "THREADS (the one that failed or is stuck is usually the game main thread)\n  [macOS UI thread]\n    running\n      mach_msg+0x18\n"
            "  [game main thread]\n    Windows thread id 0x100 (this thread wrote the report)\n    running\n"
            "      f_0040a000                    game code: function 0040a000 (Game.exe)\n      f_00401000                    game code: function 00401000 (Game.exe)\n"
            "    last Windows calls (oldest first):\n      Sleep x3\n\nLOADED GAME CODE\n  00400000  Game.exe\n\nLOG (end of %@/Games/T/t.log)\nopened %@/Games/T/save by %@\nlast line\n",
            home, home, home, me];
        NSString *text = crashlog_compose(full, @"Test Game stopped unexpectedly.", @"resolution 1920x1080", nil);
        CHECK(![text containsString:home] && ![text containsString:[@"/Users/" stringByAppendingString:me]]);
        CHECK(me.length < 3 || [text rangeOfString:crashlog_word(me) options:NSRegularExpressionSearch].location == NSNotFound);
        CHECK(![text containsString:@"DS_LOG_FILE"]);                                         /* the settings line stays out */
        CHECK([text containsString:@"access violation"] && [text containsString:@"where: x86 0040a0b0"] && [text containsString:@"f_0040a000"]);
        CHECK([text containsString:@"Session log (last lines):"] && [text containsString:@"last line"] && ![text containsString:@"Sleep x3"]);
        CHECK([text containsString:@"Options: resolution 1920x1080"] && [text containsString:@"macOS: "] && [text containsString:@"Mac: "]);
        CHECK([crashlog_title(@"x", text) isEqualToString:@"Crash: Test Game: The game's code stopped: access violation."]);

        /* a report macOS writes (.ips): Apple's layout, every section; the image UUIDs kept, the home folder not */
        {
            NSString *dir = [(getenv("CRASHLOG_TEST_DIR") ? @(getenv("CRASHLOG_TEST_DIR")) : NSTemporaryDirectory()) stringByAppendingPathComponent:[NSUUID UUID].UUIDString];
            [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
            NSString *ips = [dir stringByAppendingPathComponent:@"Game-2026-01-01-000000.ips"];
            NSMutableArray *frames = [NSMutableArray array]; for (int k = 0; k < 30; k++) [frames addObject:@{@"imageOffset": @(4096 + k), @"symbol": k == 2 ? [@"" stringByPaddingToLength:300 withString:@"long_cpp_name" startingAtIndex:0] : [NSString stringWithFormat:@"fn%d", k], @"symbolLocation": @(k), @"imageIndex": @(k % 2)}];
            NSDictionary *body = @{@"procName": @"Game", @"pid": @4242, @"procPath": [home stringByAppendingPathComponent:@"Games/Game.app/Contents/MacOS/Game"], @"cpuType": @"ARM-64",
                                   @"parentProc": @"launchd", @"parentPid": @1, @"captureTime": @"2026-01-01 00:00:00.0000 +0000", @"modelCode": @"Mac14,6",
                                   @"osVersion": @{@"train": @"macOS 27.3", @"build": @"26C5047e"}, @"crashReporterKey": @"SECRET-MACHINE-KEY",
                                   @"exception": @{@"type": @"EXC_BAD_ACCESS", @"signal": @"SIGSEGV", @"codes": @"0x0000000000000001, 0x0000000000000000", @"subtype": @"KERN_INVALID_ADDRESS at 0x0"},
                                   @"termination": @{@"namespace": @"SIGNAL", @"code": @11, @"indicator": @"Segmentation fault: 11"}, @"faultingThread": @1,
                                   @"threads": @[@{@"queue": @"com.apple.main-thread", @"frames": @[frames[0]]},
                                                 @{@"triggered": @YES, @"frames": frames, @"threadState": @{@"x": @[@{@"value": @1}, @{@"value": @2}, @{@"value": @3}, @{@"value": @4}, @{@"value": @5}],
                                                     @"fp": @{@"value": @16}, @"lr": @{@"value": @17}, @"sp": @{@"value": @18}, @"pc": @{@"value": @19}, @"cpsr": @{@"value": @20}, @"far": @{@"value": @0}, @"esr": @{@"value": @0x92000006, @"description": @"(Data Abort) byte read"}}}],
                                   @"usedImages": @[@{@"base": @4294967296, @"size": @65536, @"uuid": @"1b4e28ba-2fa1-11d2-883f-0016d3cca427", @"name": @"Game", @"path": [home stringByAppendingPathComponent:@"Games/Game.app/Contents/MacOS/Game"]},
                                                    @{@"base": @6442450944, @"size": @4096, @"uuid": @"0e6b2b51-0000-0000-0000-000000000000", @"name": @"libsystem_kernel.dylib", @"path": @"/usr/lib/system/libsystem_kernel.dylib"}]};
            NSString *json = [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:body options:0 error:nil] encoding:NSUTF8StringEncoding];
            [[@"{\"app_name\":\"Game\"}\n" stringByAppendingString:json] writeToFile:ips atomically:YES encoding:NSUTF8StringEncoding error:nil];
            NSArray *apple = crashlog_apple_text(ips, @"abc1234");
            CHECK(apple.count == 2);
            NSArray *r = crashlog_report(@"abc1234", @"window", @"Test Game stopped unexpectedly.", nil, apple, @[@"last log line"]);
            NSString *t = r[0], *st = r[1];
            for (NSString *sec in @[@"Process:", @"Path:", @"Identifier:", @"Version:", @"Code Type:", @"Date/Time:", @"OS Version:", @"Hardware Model:", @"Exception Type:",
                                    @"Exception Codes:", @"Termination Reason:", @"Triggered by Thread:", @"Thread 1 Crashed::", @"Thread 0::  Dispatch queue: com.apple.main-thread",
                                    @"Thread 1 crashed with ARM Thread State (64-bit):", @"pc: 0x0000000000000013", @"Binary Images:", @"<1b4e28ba-2fa1-11d2-883f-0016d3cca427>", @"last log line"])
                if (![t containsString:sec]) { fprintf(stderr, "FAIL: no \"%s\" in the report\n", sec.UTF8String); fails++; }
            CHECK(![t containsString:@"Crashed:::"] && [t containsString:@"29  libsystem_kernel.dylib"] && ![t containsString:@"SECRET-MACHINE-KEY"] && ![t containsString:home]);
            CHECK(![t containsString:[@"" stringByPaddingToLength:120 withString:@"long_cpp_name" startingAtIndex:0]]);   /* long symbols cut */
            CHECK([st containsString:@"Thread 1 Crashed::"] && ![st containsString:@"Binary Images:"] && st.length < t.length);
            NSURL *lu = crashlog_issue_url(@"Crash: x", st);
            CHECK(lu.absoluteString.length <= CRASHLOG_URL_MAX && [lu.absoluteString containsString:@"clipboard"]);
            [NSFileManager.defaultManager removeItemAtPath:dir error:nil];
        }

        /* the issue link: GitHub's limit kept, '+' and '&' escaped (a '+' would read as a space) */
        NSMutableString *big = [NSMutableString string]; for (int k = 0; k < 400; k++) [big appendString:@"  f_00401000 + 0x10 & more text here\n"];
        NSURL *u = crashlog_issue_url(@"Crash: a + b", big);
        CHECK(u && u.absoluteString.length <= CRASHLOG_URL_MAX && [u.absoluteString hasPrefix:@"https://github.com/owner/test-game/issues/new?labels=crash&title=Crash%3A%20a%20%2B%20b&body="]);
        CHECK([u.absoluteString containsString:@"%2B%200x10%20%26"] && [u.absoluteString containsString:@"cut%3A"]);

        /* the folder keeps the newest 20 */
        NSString *base = getenv("CRASHLOG_TEST_DIR") ? @(getenv("CRASHLOG_TEST_DIR")) : NSTemporaryDirectory();
        NSString *data = [base stringByAppendingPathComponent:[NSUUID UUID].UUIDString], *logs = [data stringByAppendingPathComponent:@"crash-logs"];
        [NSFileManager.defaultManager createDirectoryAtPath:logs withIntermediateDirectories:YES attributes:nil error:nil];
        for (int k = 0; k < 25; k++) [@"old" writeToFile:[logs stringByAppendingPathComponent:[NSString stringWithFormat:@"crash-2020-01-01_00-00-%02d.txt", k]] atomically:YES encoding:NSUTF8StringEncoding error:nil];
        NSString *saved = crashlog_save(text, data, @"crash");
        NSArray *left = [NSFileManager.defaultManager contentsOfDirectoryAtPath:logs error:nil];
        CHECK(saved && left.count == CRASHLOG_KEPT && [left containsObject:saved.lastPathComponent] && ![left containsObject:@"crash-2020-01-01_00-00-05.txt"]);

        /* the option: on with nothing stored, off when turned off */
        unsetenv("CRASH_LOG");
        CHECK(crashlog_pref_on(@{}) && crashlog_pref_on(@{CRASHLOG_KEY: @"on"}) && !crashlog_pref_on(@{CRASHLOG_KEY: @"off"}));
        [@{CRASHLOG_KEY: @"off"} writeToFile:[data stringByAppendingPathComponent:@"launcher.plist"] atomically:YES];
        CHECK(!crashlog_enabled(data));
        setenv("CRASH_LOG", "1", 1); CHECK(crashlog_enabled(data)); unsetenv("CRASH_LOG");

        if (getenv("CRASHLOG_SHOT")) {   /* the window, drawn off screen */
            [NSApplication sharedApplication];
            CrashLogPanel *p = [CrashLogPanel new]; NSWindow *w = crashlog_window(p, @"Test Game stopped unexpectedly.", text, saved);
            NSView *v = w.contentView.superview ?: w.contentView; NSBitmapImageRep *rep = [v bitmapImageRepForCachingDisplayInRect:v.bounds];
            [v cacheDisplayInRect:v.bounds toBitmapImageRep:rep];
            [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:@(getenv("CRASHLOG_SHOT")) atomically:YES];
        }
        [NSFileManager.defaultManager removeItemAtPath:data error:nil];
    }
    if (fails) { fprintf(stderr, "%d failed\n", fails); return 1; }
    printf("crash_log_test: all passed\n");
    return 0;
}
