// Rainbow Six's launch window on macOS (the co-op mod's launcher), the counterpart of linux_launcher/r6_launcher.py and
// laid out the same: the game's own main-menu art as a banner, the Controls row (Classic / Modern / Keyboard Only /
// Custom), and a button per group of settings that opens it as a panel of rows (click or arrow keys to change; text
// rows edit in place). KEY GUIDE lists every action's keys and rebinds any of them (click, then press a key or a mouse
// button). Built instead of launcher.m for Rainbow Six (tools/build_app.sh).
//
// Everything is written, on Play only, where the game reads it: options in <data>/registry.txt (the runtime's registry:
// key<TAB>name<TAB>type<TAB>hex), controls in <data>/game/sherman.kmp. The rows, actions, key names and the layouts
// come from r6coop-launcher.json, which the mod ships next to its RainbowSix.exe (shared with the Windows and Linux
// launchers); without it the window has only Quit and Play (and the game its own Options screen). The banner
// is <game>/data/bitmap/mm_bg.RSB from the player's own copy.
//
// Dressed as the game is: the game's own title keyed out of its main menu (mm_bg.RSB) over frames of its intro and
// ending, the menu's operatives and the store's screenshots drifting and crossfading behind the window, dust drifting,
// far shots flashing, a portrait (the box's operative, else the menu's) in a teal sight's frame with a scan sweeping
// down it, the menus' teal brackets on translucent panels. The still part is drawn once into a picture and again only
// when what it shows changes; the glows are sprites drawn once; the timer runs in the modal loop's mode: 60 fps.
// Art: <data>/art (tools/r6_art.py at install: intro-<n>.jpg, the movies' frames; store-portrait.jpg, gog-shot-<n>.jpg,
// GOG's box and screenshots), else Contents/Resources/art. DS_LAUNCHER_TIME=<s> (the clock), DS_LAUNCHER_ART=<folder>,
// DS_LAUNCHER_TIMING=1 and DS_LAUNCHER_HOME=<folder> (the settings and art from there, not the data folder) for tests.
#import <AppKit/AppKit.h>
#import <GameController/GameController.h>
#import <QuartzCore/QuartzCore.h>
#import <CommonCrypto/CommonDigest.h>
#include "../runtime/edition.h"
#include "crash_log.h"

static NSString *const REG_KEY = @"hklm\\software\\red storm entertainment\\tom clancy's rainbow six";
enum { REG_SZ = 1, REG_DWORD = 4, KMP_N = 257 };
uint8_t ds_mac_vk(uint16_t code);                 /* main.m: a Mac key code's Windows virtual key */

// ---------------------------------------------------------------- settings: registry.txt and sherman.kmp
/* the runtime's registry.txt, kept whole: values of the game's key read and replaced, every other line as it was */
static NSMutableArray<NSString *> *reg_lines;
static NSArray<NSString *> *reg_fields(NSString *line, NSString *name)   /* the line's fields if it is the game's value `name` */
{
    NSArray<NSString *> *p = [line componentsSeparatedByString:@"\t"];
    if (p.count != 4 || [p[0] caseInsensitiveCompare:REG_KEY] != NSOrderedSame || [p[1] caseInsensitiveCompare:name] != NSOrderedSame) return nil;
    return p;
}
static void reg_load(NSString *path)
{
    NSData *d = [NSData dataWithContentsOfFile:path];   /* Latin-1: every byte round-trips */
    NSString *s = d ? [[NSString alloc] initWithData:d encoding:NSISOLatin1StringEncoding] : @"";
    reg_lines = [[s componentsSeparatedByString:@"\n"] mutableCopy];
    if ([reg_lines.lastObject isEqualToString:@""]) [reg_lines removeLastObject];
}
static NSData *unhex(NSString *h)
{
    h = [h stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSMutableData *d = [NSMutableData dataWithCapacity:h.length / 2];
    for (NSUInteger k = 0; k + 1 < h.length; k += 2) { unsigned v; if (sscanf([h substringWithRange:NSMakeRange(k, 2)].UTF8String, "%2x", &v) != 1) break; uint8_t b = (uint8_t)v; [d appendBytes:&b length:1]; }
    return d;
}
static BOOL reg_get(NSString *name, uint32_t *type, NSData **data)
{
    for (NSString *line in reg_lines) { NSArray *p = reg_fields(line, name); if (!p) continue; *type = (uint32_t)[p[2] intValue]; *data = unhex(p[3]); return YES; }
    return NO;
}
static void reg_delete(NSString *name)
{
    for (NSInteger k = (NSInteger)reg_lines.count - 1; k >= 0; k--) if (reg_fields(reg_lines[k], name)) [reg_lines removeObjectAtIndex:k];
}
static void reg_set(NSString *name, uint32_t type, NSData *data)
{
    NSMutableString *hex = [NSMutableString stringWithCapacity:data.length * 2];
    for (NSUInteger k = 0; k < data.length; k++) [hex appendFormat:@"%02x", ((const uint8_t *)data.bytes)[k]];
    NSString *line = [NSString stringWithFormat:@"%@\t%@\t%u\t%@", REG_KEY, name, type, hex];
    for (NSUInteger k = 0; k < reg_lines.count; k++) if (reg_fields(reg_lines[k], name)) { reg_lines[k] = line; return; }
    [reg_lines addObject:line];
}
static BOOL reg_save(NSString *path, NSError **err)
{
    [NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *s = [[reg_lines componentsJoinedByString:@"\n"] stringByAppendingString:@"\n"];
    return [[s dataUsingEncoding:NSISOLatin1StringEncoding allowLossyConversion:YES] writeToFile:path options:NSDataWritingAtomic error:err];   /* a temporary file, then renamed */
}

/* a spec value as text (the JSON may give a number) */
static NSString *str(id v) { return [v isKindOfClass:NSString.class] ? v : [v isKindOfClass:NSNumber.class] ? [v stringValue] : nil; }
static NSArray *arr(id v) { return [v isKindOfClass:NSArray.class] ? v : @[]; }
static NSDictionary *dict(id v) { return [v isKindOfClass:NSDictionary.class] ? v : @{}; }
static NSData *latin1(NSString *s) { return [s ?: @"" dataUsingEncoding:NSISOLatin1StringEncoding allowLossyConversion:YES]; }

static NSString *read_value(NSDictionary *row)
{
    uint32_t type; NSData *d; NSString *reg = str(row[@"reg"]);
    if (!reg || !reg_get(reg, &type, &d)) return str(row[@"default"]) ?: @"";
    if ([str(row[@"store"]) isEqualToString:@"dword"] && type == REG_DWORD && d.length == 4) { uint32_t v; memcpy(&v, d.bytes, 4); return [NSString stringWithFormat:@"%u", v]; }
    NSUInteger n = 0; while (n < d.length && ((const uint8_t *)d.bytes)[n]) n++;   /* REG_SZ, or the game's number-as-text; the NUL may be missing ("TRUE" in 4 bytes) */
    return [[NSString alloc] initWithBytes:d.bytes length:n encoding:NSISOLatin1StringEncoding] ?: @"";
}
static void write_value(NSDictionary *row, NSString *value)
{
    NSString *reg = str(row[@"reg"]), *store = str(row[@"store"]) ?: @"sz";
    if (!reg || [str(row[@"type"]) isEqualToString:@"controls"]) return;
    if ([store isEqualToString:@"dword"]) { uint32_t v = (uint32_t)strtoll(value.UTF8String ?: "0", NULL, 10); reg_set(reg, REG_DWORD, [NSData dataWithBytes:&v length:4]); }
    else if ([store isEqualToString:@"dwordtext"]) reg_set(reg, REG_DWORD, latin1(value));    /* the game's own form: text, type 4 */
    else { NSMutableData *d = [latin1(value) mutableCopy]; [d appendBytes:"" length:1]; reg_set(reg, REG_SZ, d); }
}

/* a file in a folder, whatever the case of its name on disk (the game writes some with capitals) */
static NSString *find_ci(NSString *dir, NSString *name)
{
    for (NSString *f in [NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil])
        if ([f caseInsensitiveCompare:name] == NSOrderedSame) return [dir stringByAppendingPathComponent:f];
    return nil;
}
/* the whole 257-byte sherman.kmp: byte 0 the mouselook flag, then the action of each key code. A short file reads as
 * the game reads it: its last byte repeated to the end. nil when there is none. */
static NSMutableData *read_kmp(NSString *path)
{
    NSData *d = path ? [NSData dataWithContentsOfFile:path] : nil; if (!d.length) return nil;
    NSMutableData *t = [NSMutableData dataWithLength:KMP_N]; uint8_t *p = t.mutableBytes; const uint8_t *s = d.bytes;
    for (NSUInteger k = 0; k < KMP_N; k++) p[k] = s[MIN(k, d.length - 1)];
    return t;
}

/* RSB: u32 version, width, height, 0, bit counts R G B A (5 6 5 0), then 16-bit pixels, top row first. Rows y0..y1
 * of it as an image (Core Graphics has no 5-6-5 format: widened to 8 bits a channel). */
static NSImage *read_rsb(NSString *path, uint32_t y0, uint32_t y1)
{
    NSData *d = [NSData dataWithContentsOfFile:path]; if (d.length < 32) return nil;
    uint32_t h[8]; memcpy(h, d.bytes, 32); uint32_t w = h[1], ht = h[2];
    if (h[4] != 5 || h[5] != 6 || h[6] != 5 || h[7] != 0 || !w || !ht || w > 4096 || ht > 4096 || d.length < 32 + (uint64_t)w * ht * 2) return nil;
    if (y1 > ht || y0 >= y1) { y0 = 0; y1 = ht; }
    size_t n = (size_t)w * (y1 - y0); NSMutableData *px = [NSMutableData dataWithLength:n * 4];
    const uint8_t *src = (const uint8_t *)d.bytes + 32 + (size_t)w * y0 * 2; uint8_t *o = px.mutableBytes;
    for (size_t k = 0; k < n; k++) {
        uint16_t v = (uint16_t)(src[2 * k] | src[2 * k + 1] << 8); uint8_t r = v >> 11, g = (v >> 5) & 63, b = v & 31;
        o[4 * k] = (uint8_t)(r << 3 | r >> 2); o[4 * k + 1] = (uint8_t)(g << 2 | g >> 4); o[4 * k + 2] = (uint8_t)(b << 3 | b >> 2); o[4 * k + 3] = 255;
    }
    CGDataProviderRef dp = CGDataProviderCreateWithCFData((__bridge CFDataRef)px); CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGImageRef img = CGImageCreate(w, y1 - y0, 8, 32, w * 4, cs, (CGBitmapInfo)kCGImageAlphaNoneSkipLast, dp, NULL, false, kCGRenderingIntentDefault);
    CGColorSpaceRelease(cs); CGDataProviderRelease(dp);
    NSImage *r = img ? [[NSImage alloc] initWithCGImage:img size:NSMakeSize(w, y1 - y0)] : nil; if (img) CGImageRelease(img);
    return r;
}

// ---------------------------------------------------------------- the spec
static NSMutableDictionary<NSString *, NSDictionary *> *rows;    /* id -> row */
static NSMutableArray<NSString *> *row_order;                     /* the spec's order (new registry lines are added in it) */
static NSArray<NSString *> *top_ids; static NSArray<NSDictionary *> *groups, *actions;
static NSMutableDictionary<NSString *, NSString *> *values;      /* id -> the value shown (and written on Play) */
static NSMutableDictionary<NSString *, NSData *> *layouts;       /* classic, modern, keyboard: 257 bytes each */
static NSMutableData *keys;                                       /* the key map being edited */
static NSMutableDictionary<NSNumber *, NSString *> *key_names; static NSMutableDictionary<NSNumber *, NSNumber *> *vk_to_code;
static NSDictionary *mouse; static NSString *version, *kmp_file; static BOOL have_spec;

static NSString *layout_name(void)
{
    for (NSString *n in layouts) if ([layouts[n] isEqualToData:keys]) return n;
    return @"custom";
}
static BOOL number(NSString *s, double *out)   /* float() of the Linux launcher: the whole text a number */
{
    const char *c = s.UTF8String; char *e; if (!c || !*c) return NO;
    double v = strtod(c, &e); while (*e == ' ') e++;
    if (e == c || *e) return NO;
    *out = v; return YES;
}
/* Edgegap and the lobby (the ONLINE card): the client, and what the rows below need of it */
#include "edgegap_client.m"
#import <objc/runtime.h>
@interface EGBlockTarget : NSObject                               /* a button's action as a block (the relay sheet's Cancel) */
- (instancetype)initWithBlock:(void (^)(void))b;
- (void)fire;
@end
@implementation EGBlockTarget { void (^_b)(void); }
- (instancetype)initWithBlock:(void (^)(void))b { if ((self = [super init])) _b = [b copy]; return self; }
- (void)fire { if (_b) _b(); }
@end
static NSDictionary *relay_running;                               /* a relay this launcher started on the player's account */
static BOOL row_secret(NSString *rid) { return [rows[rid][@"secret"] boolValue]; }   /* the passphrase and token: shown as dots */
static NSArray<NSDictionary *> *choices(NSString *rid) { return arr(rows[rid][@"choices"]); }
static NSInteger choice_index(NSString *rid)
{
    NSArray<NSDictionary *> *ch = choices(rid);
    if ([str(rows[rid][@"type"]) isEqualToString:@"controls"]) {
        NSString *n = layout_name();
        for (NSUInteger i = 0; i < ch.count; i++) if ([str(ch[i][@"value"]) isEqualToString:n]) return (NSInteger)i;
        return (NSInteger)ch.count - 1;
    }
    NSString *v = values[rid] ?: @"";
    for (NSUInteger i = 0; i < ch.count; i++) { NSString *c = str(dict(ch[i])[@"value"]); if (c && [c caseInsensitiveCompare:v] == NSOrderedSame) return (NSInteger)i; }
    double x, c0, best = INFINITY; NSInteger bi = -1;
    if (ch.count && number(v, &x) && number(str(ch[0][@"value"]), &c0))   /* decimals (volumes, brightness, mouse speed): the nearest step */
        for (NSUInteger i = 0; i < ch.count; i++) { double c; if (number(str(ch[i][@"value"]), &c) && fabs(c - x) < best) { best = fabs(c - x); bi = (NSInteger)i; } }
    return bi;
}
static void row_label(NSString *rid, NSString **val, NSString **note)
{
    NSDictionary *r = rows[rid]; *note = str(r[@"note"]) ?: @"";
    if ([str(r[@"type"]) isEqualToString:@"text"]) { *val = values[rid].length ? (row_secret(rid) ? eg_masked(values[rid]) : values[rid]) : @"(none)"; return; }
    if ([str(r[@"type"]) isEqualToString:@"action"]) {             /* the running relay: stop it */
        *val = @"Stop It"; *note = [NSString stringWithFormat:@"Running %@ %@", [relay_running[@"location"] length] ? @"in" : @"at",
                                    [relay_running[@"location"] length] ? relay_running[@"location"] : relay_running[@"address"] ?: @""]; return;
    }
    NSInteger i = choice_index(rid);
    if (i < 0) { *val = values[rid] ?: @""; return; }
    NSDictionary *c = dict(choices(rid)[i]);
    *val = str(c[@"label"]) ?: str(c[@"value"]) ?: @""; if ([str(c[@"note"]) length]) *note = str(c[@"note"]);
}
static void cycle(NSString *rid, NSInteger d)
{
    NSDictionary *r = rows[rid]; NSArray<NSDictionary *> *ch = choices(rid); NSString *type = str(r[@"type"]);
    if ([type isEqualToString:@"text"] || !ch.count) return;
    NSInteger i = choice_index(rid);
    if ([type isEqualToString:@"controls"]) {
        NSMutableArray<NSString *> *presets = [NSMutableArray array];   /* Custom comes from editing keys */
        for (NSDictionary *c in ch) if (layouts[str(c[@"value"]) ?: @""]) [presets addObject:str(c[@"value"])];
        if (!presets.count) return;
        NSInteger n = (NSInteger)presets.count; i = (i >= 0 && i < n) ? i : (d > 0 ? -1 : 0);
        [keys setData:layouts[presets[((i + d) % n + n) % n]]];
        return;
    }
    NSInteger n = (NSInteger)ch.count;
    i = i >= 0 ? ((i + d) % n + n) % n : (d > 0 ? 0 : n - 1);
    values[rid] = str(ch[i][@"value"]) ?: @"";
    void refresh_top(void); refresh_top();         /* rows shown only for some values (Play Online's room codes) */
}

/* a "modes" row (Mission Resolution) also offers this display's own sizes, the ones main.m gives the game's mode list
 * (DS_DISPLAY_MODES: its pixels, then on a MacBook with a notch the 16:10 area below it); the host shows any size
 * letterboxed. Sorted by width, then height, as the Linux launcher. */
static void add_modes(void)
{
    NSMutableArray *sizes = [NSMutableArray array]; const char *e = getenv("DS_DISPLAY_MODES");
    for (NSString *m in e ? [@(e) componentsSeparatedByString:@","] : @[]) {
        NSArray *p = [m componentsSeparatedByString:@"x"]; if (p.count != 2) continue;
        [sizes addObject:@[@([p[0] intValue]), @([p[1] intValue]), sizes.count ? @"This display, below the notch" : @"This display"]];
    }
    for (NSString *rid in row_order) {
        if (![rows[rid][@"modes"] boolValue]) continue;
        NSMutableArray *ch = [choices(rid) mutableCopy];
        for (NSArray *z in sizes) {
            long w = [z[0] longValue], h = [z[1] longValue]; NSString *v = [NSString stringWithFormat:@"%ldx%ld", w, h];
            if (w < 640 || h < 480 || w > 8192 || h > 8192) continue;
            BOOL have = NO; for (NSDictionary *c in ch) if ([str(dict(c)[@"value"]) isEqualToString:v]) have = YES;
            if (!have) [ch addObject:@{@"value": v, @"label": [NSString stringWithFormat:@"%ld x %ld", w, h], @"note": z[2]}];
        }
        [ch sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
            NSArray *pa = [str(dict(a)[@"value"]) componentsSeparatedByString:@"x"], *pb = [str(dict(b)[@"value"]) componentsSeparatedByString:@"x"];
            long aw = pa.count == 2 ? [pa[0] intValue] : 0, ah = pa.count == 2 ? [pa[1] intValue] : 0, bw = pb.count == 2 ? [pb[0] intValue] : 0, bh = pb.count == 2 ? [pb[1] intValue] : 0;
            return aw != bw ? (aw < bw ? NSOrderedAscending : NSOrderedDescending) : ah != bh ? (ah < bh ? NSOrderedAscending : NSOrderedDescending) : NSOrderedSame;
        }];
        NSMutableDictionary *r = [rows[rid] mutableCopy]; r[@"choices"] = ch; rows[rid] = r;
    }
}
/* The Mac's own rows, not in the mod's spec (shared with Windows and Linux): Mouse Input after the game's Mouse Speed,
 * kept in registry.txt under a name the game never reads. Raw is a mouse's own counts (main.m, GameController);
 * macOS Pointer is the pointer's motion, with the Mac's tracking speed. */
static void add_mac_rows(void)
{
    NSString *rid = @"mac_mouse_input";
    rows[rid] = @{@"id": rid, @"label": @"Mouse Input", @"type": @"choice", @"reg": @"R6MacMouseInput", @"store": @"sz", @"default": @"raw",
                  @"note": @"", @"choices": @[
                      @{@"value": @"raw", @"label": @"Raw", @"note": @"The mouse's own movement, in even steps"},
                      @{@"value": @"macos", @"label": @"macOS Pointer", @"note": @"The pointer's movement, at this Mac's tracking speed"}]};
    [row_order addObject:rid];
    NSMutableArray *g = [groups mutableCopy]; BOOL placed = NO;
    for (NSUInteger k = 0; k < g.count && !placed; k++) {
        NSMutableArray *ids = [g[k][@"rows"] mutableCopy]; NSUInteger at = [ids indexOfObject:@"mouse_speed"];
        if (at == NSNotFound) continue;
        [ids insertObject:rid atIndex:at + 1]; NSMutableDictionary *d = [g[k] mutableCopy]; d[@"rows"] = ids; g[k] = d; placed = YES;
    }
    if (!placed) [rows removeObjectForKey:rid], [row_order removeObject:rid];   /* no Mouse Speed row: no panel for it */
    /* the crash log (crash_log.h): its own panel, before KEY GUIDE; Play passes it on as CRASH_LOG (apply) */
    NSString *cid = @"mac_crash_log"; NSArray *cc = crashlog_choices();
    rows[cid] = @{@"id": cid, @"label": @"Crash Log", @"type": @"choice", @"reg": @"R6MacCrashLog", @"store": @"sz", @"default": @"on", @"note": @"",
                  @"choices": @[@{@"value": @"on", @"label": cc[0][@"label"], @"note": cc[0][@"note"]}, @{@"value": @"off", @"label": cc[1][@"label"], @"note": cc[1][@"note"]}]};
    [row_order addObject:cid];
    NSUInteger at = g.count; if (at && [g.lastObject[@"guide"] boolValue]) at--;
    [g insertObject:@{@"title": @"CRASH LOG", @"rows": @[cid], @"guide": @NO, @"caption": CRASHLOG_CAPTION} atIndex:at];
    groups = g;
}
/* the settings the host reads, as environment (before main.m makes the Metal layer and the game starts): Frame Rate
 * (R6CoopFrameRate; the mod leaves pacing to the host) as DSR_FPSCAP, 0 the host's own, 1000 unlimited without vsync;
 * Screen (FullScreen; the game itself always draws full screen natively) as DS_WINDOW_MODE. One the player set
 * already (a terminal) wins. */
static NSString *value_of_reg(NSString *reg)
{
    for (NSString *rid in row_order) { NSString *r = str(rows[rid][@"reg"]); if (r && [r caseInsensitiveCompare:reg] == NSOrderedSame) return values[rid]; }   /* (nil compares as the same) */
    return nil;
}
static void apply(void)
{
    NSString *fps = value_of_reg(@"R6CoopFrameRate"), *full = value_of_reg(@"FullScreen");
    if ([fps isEqualToString:@"1000"]) { setenv("DSR_FPSCAP", "0", 0); setenv("DSR_VSYNC", "0", 0); }   /* overwrite 0: the player's stays */
    else if (fps.intValue > 0) setenv("DSR_FPSCAP", [NSString stringWithFormat:@"%d", fps.intValue].UTF8String, 0);
    if (full) setenv("DS_WINDOW_MODE", [full caseInsensitiveCompare:@"FALSE"] == NSOrderedSame ? "windowed" : "fullscreen", 0);
    if ([value_of_reg(@"R6MacMouseInput") isEqualToString:@"macos"]) setenv("DS_MOUSE", "macos", 0);
    setenv("CRASH_LOG", [value_of_reg(@"R6MacCrashLog") isEqualToString:@"off"] ? "0" : "1", 1);   /* the crash log (main.m) */
}

// ---------------------------------------------------------------- Play Online (docs/R6-RELAY.md)
/* Internet co-op through the relay, as linux_launcher/r6_online.py (Windows and Linux): the launcher's own rows (not in
 * the mod's spec), room codes, and what Play sets: the runtime's R6_RELAY* environment (relay.c) and the game options
 * relay play needs, each player's own value kept under R6RelaySaved.<name> and put back once Play Online is Off. */
const char *r6_launcher_exe;                                      /* main.m: the mod's RainbowSix.exe (--exe) */
static NSString *const CODE_ALPHABET = @"BCDFGHJKMPQRTVWXY2346789";   /* as r6relay.py: no vowels, no 0/O, 1/I/L or 5/S */
enum { CODE_LEN = 6 };
/* no relay is built in: the player names theirs (or a friend's) under Multiplayer, Relay, and it is kept */
static NSString *const DEFAULT_RELAY = @"", *const LOCAL_PORT = @"2356", *const SAVED = @"R6RelaySaved.";
static NSArray<NSString *> *top_all;                              /* the top rows; top_ids: those shown now */
static NSString *canon(NSString *c)                               /* a code as typed: any case, dashes and spaces */
{
    NSArray *parts = [c ?: @"" componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    return [[[parts componentsJoinedByString:@""] uppercaseString] stringByReplacingOccurrencesOfString:@"-" withString:@""];
}
static BOOL valid_code(NSString *c)
{
    if (c.length != CODE_LEN) return NO;
    for (NSUInteger k = 0; k < c.length; k++) if ([CODE_ALPHABET rangeOfString:[c substringWithRange:NSMakeRange(k, 1)]].location == NSNotFound) return NO;
    return YES;
}
static NSString *pretty(NSString *c) { return valid_code(c) ? [NSString stringWithFormat:@"%@-%@", [c substringToIndex:3], [c substringFromIndex:3]] : c; }
static NSString *new_code(void)
{
    NSMutableString *c = [NSMutableString string];
    for (int k = 0; k < CODE_LEN; k++) [c appendString:[CODE_ALPHABET substringWithRange:NSMakeRange(arc4random_uniform((uint32_t)CODE_ALPHABET.length), 1)]];
    return c;
}
/* Where the relay comes from (the ONLINE card, "Relay From"): an address typed under Relay (Fly.io, or any relay), a
 * running Edgegap relay's address and port, a lobby that starts relays on Edgegap for a group (edgegap-kit's lobby),
 * or the player's own Edgegap account (Host starts a relay on it; quitting offers to stop it). The lobby passphrase and
 * the token are kept in the player's Application Support folder (readable by them alone), never in the game's
 * registry.txt, a log or the game's environment. */
static NSString *const EDGEGAP_GAME = @"rainbow-six";            /* the game's name at a lobby */
static NSString *relay_resolved, *code_resolved;                  /* Play: the relay the lobby or Edgegap gave, a joiner's code from the lobby */
static NSString *launcher_data;                                   /* the data folder (registry.txt) */
static NSString *secrets_path(void)
{
    const char *e = getenv("R6_EDGEGAP_SECRETS");
    if (e && *e) return @(e);
    NSString *as = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject ?: NSHomeDirectory();
    return [[as stringByAppendingPathComponent:@"Rainbow Six Launcher"] stringByAppendingPathComponent:@"edgegap.json"];
}
static BOOL row_visible(NSString *rid)                            /* "visible_if": {row: value or [values]}, all of them */
{
    if ([rid isEqualToString:@"eg_stop"]) return relay_running != nil;
    if ([rid isEqualToString:@"relay_server"] && [values[@"relay_from"] isEqualToString:@"account"]) return [values[@"online_mode"] isEqualToString:@"join"];   /* joining: the host's relay */
    NSDictionary *w = dict(rows[rid][@"visible_if"]);
    for (NSString *k in w) {
        NSArray *any = [w[k] isKindOfClass:NSArray.class] ? w[k] : @[str(w[k]) ?: @""];
        if (![any containsObject:values[k] ?: @""]) return NO;
    }
    return YES;
}
static NSArray<NSString *> *visible_rows(NSArray<NSString *> *ids)
{
    NSMutableArray *t = [NSMutableArray array]; for (NSString *rid in ids) if (row_visible(rid)) [t addObject:rid];
    return t;
}
void refresh_top(void)
{
    if (!top_all) return;
    NSMutableArray *t = [NSMutableArray array]; for (NSString *rid in top_all) if (row_visible(rid)) [t addObject:rid];
    top_ids = t;
}
static void add_online_rows(void)
{
    NSArray *ON = @[@"host", @"join"];
    NSArray<NSDictionary *> *add = @[
        @{@"id": @"online_mode", @"label": @"Play Online", @"type": @"choice", @"reg": @"R6RelayMode", @"store": @"sz", @"default": @"off", @"note": @"",
          @"choices": @[@{@"value": @"off", @"label": @"Off", @"note": @"LAN games and addresses, as set in Multiplayer"},
                        @{@"value": @"host", @"label": @"Host a Room", @"note": @"Friends join with your room code; no ports or firewall to set up"},
                        @{@"value": @"join", @"label": @"Join a Room", @"note": @"Type the host's room code below"}]},
        @{@"id": @"host_code", @"label": @"Your Room Code", @"type": @"text", @"reg": @"R6RelayHostCode", @"store": @"sz", @"default": @"", @"textmax": @7,
          @"note": @"Give it to your friends. In the game: Multiplayer, Create Game", @"visible_if": @{@"online_mode": @"host"}},
        @{@"id": @"join_code", @"label": @"Room Code", @"type": @"text", @"reg": @"R6RelayJoinCode", @"store": @"sz", @"default": @"", @"textmax": @7,
          @"note": @"In the game: Multiplayer, Manual Join, Join", @"visible_if": @{@"online_mode": @"join"}},
        @{@"id": @"relay_from", @"label": @"Relay From", @"type": @"choice", @"reg": @"R6RelayFrom", @"store": @"sz", @"default": @"fly", @"note": @"", @"visible_if": @{@"online_mode": ON},
          @"choices": @[@{@"value": @"fly", @"label": @"Fly.io", @"note": @"A relay's address, below: on Fly.io, or anywhere"},
                        @{@"value": @"edgegap", @"label": @"Edgegap", @"note": @"A running Edgegap relay: its address and :port, below"},
                        @{@"value": @"lobby", @"label": @"Edgegap Lobby", @"note": @"Your group's lobby starts the relay. No account needed"},
                        @{@"value": @"account", @"label": @"Your Edgegap", @"note": @"Hosting starts a relay on your own Edgegap account"}]},
        @{@"id": @"relay_server", @"label": @"Relay", @"type": @"text", @"reg": @"R6RelayServer", @"store": @"sz", @"default": DEFAULT_RELAY, @"textmax": @120,
          @"note": @"The relay everyone in the room uses (yours or a friend's): name or name:port", @"visible_if": @{@"online_mode": ON, @"relay_from": @[@"fly", @"edgegap", @"account"]}},
        @{@"id": @"lobby_url", @"label": @"Lobby Address", @"type": @"text", @"reg": @"R6LobbyAddress", @"store": @"sz", @"default": @"", @"textmax": @120,
          @"note": @"Your group's lobby, like lobby.example.org", @"visible_if": @{@"online_mode": ON, @"relay_from": @"lobby"}},
        @{@"id": @"lobby_pass", @"label": @"Passphrase", @"type": @"text", @"secret": @YES, @"default": @"", @"textmax": @64,
          @"note": @"Your group's words. Stays on this Mac", @"visible_if": @{@"online_mode": ON, @"relay_from": @"lobby"}},
        @{@"id": @"eg_token", @"label": @"API Token", @"type": @"text", @"secret": @YES, @"default": @"", @"textmax": @160,
          @"note": @"Edgegap: Settings, Tokens. Stays on this Mac", @"visible_if": @{@"online_mode": ON, @"relay_from": @"account"}},
        @{@"id": @"eg_app", @"label": @"Edgegap App", @"type": @"text", @"reg": @"R6EdgegapApp", @"store": @"sz", @"default": @"rainbow-six-relay", @"textmax": @64,
          @"note": @"The app your relay is registered as", @"visible_if": @{@"online_mode": ON, @"relay_from": @"account"}},
        @{@"id": @"eg_version", @"label": @"App Version", @"type": @"text", @"reg": @"R6EdgegapVersion", @"store": @"sz", @"default": @"v1", @"textmax": @32,
          @"note": @"The version to start", @"visible_if": @{@"online_mode": ON, @"relay_from": @"account"}},
        @{@"id": @"eg_stop", @"label": @"Your Relay", @"type": @"action", @"default": @"", @"note": @""}];
    for (NSDictionary *r in add) if (!rows[r[@"id"]]) { rows[r[@"id"]] = r; [row_order addObject:r[@"id"]]; }
    /* the mod's own list, group, router and firewall rows are forced or unused through the relay: shown with Play Online Off */
    for (NSString *rid in @[@"online", @"group", @"router", @"firewall"]) if (rows[rid] && !rows[rid][@"visible_if"]) {
        NSMutableDictionary *r = [rows[rid] mutableCopy]; r[@"visible_if"] = @{@"online_mode": @"off"}; rows[rid] = r;
    }
    NSMutableArray *t = [top_ids mutableCopy];
    for (NSString *rid in @[@"online_mode", @"host_code", @"join_code"]) if (![t containsObject:rid]) [t addObject:rid];
    top_all = t;
    /* MULTIPLAYER (or an ONLINE panel before KEY GUIDE, when the spec has no MULTIPLAYER): where the relay comes from
     * first, then only what that needs */
    NSArray *online = @[@"relay_from", @"relay_server", @"lobby_url", @"lobby_pass", @"eg_token", @"eg_app", @"eg_version", @"eg_stop"];
    NSMutableArray *g = [groups mutableCopy]; NSInteger mp = -1;
    for (NSUInteger k = 0; k < g.count; k++) if ([g[k][@"rows"] containsObject:@"player_name"]) { mp = (NSInteger)k; break; }
    if (mp < 0) { mp = MAX(0, (NSInteger)g.count - 1); [g insertObject:@{@"title": @"ONLINE", @"rows": @[], @"guide": @NO} atIndex:(NSUInteger)mp]; }   /* before KEY GUIDE */
    NSMutableArray *ids = [g[mp][@"rows"] mutableCopy];
    [ids removeObjectsInArray:online];
    [ids insertObjects:online atIndexes:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0, online.count)]];
    NSMutableDictionary *d = [g[mp] mutableCopy]; d[@"rows"] = ids; g[mp] = d;
    groups = g;
}
/* a relay this launcher started on the player's own account: "<request id> <address> <location>" in registry.txt */
static NSDictionary *read_running(void)
{
    uint32_t t; NSData *d; if (!reg_get(@"R6EdgegapRunning", &t, &d)) return nil;
    NSUInteger n = 0; while (n < d.length && ((const uint8_t *)d.bytes)[n]) n++;
    NSArray *p = [[[NSString alloc] initWithBytes:d.bytes length:n encoding:NSISOLatin1StringEncoding] componentsSeparatedByString:@" "];
    if (p.count < 2 || ![p[0] length]) return nil;
    return @{@"request_id": p[0], @"address": p[1], @"location": p.count > 2 ? [[p subarrayWithRange:NSMakeRange(2, p.count - 2)] componentsJoinedByString:@" "] : @""};
}
static void save_running(NSDictionary *r)
{
    relay_running = r;
    if (!launcher_data) return;
    NSString *path = [launcher_data stringByAppendingPathComponent:@"registry.txt"]; NSError *e = nil;
    reg_load(path);
    if (r) { NSMutableData *v = [latin1([NSString stringWithFormat:@"%@ %@ %@", r[@"request_id"], r[@"address"], r[@"location"] ?: @""]) mutableCopy]; [v appendBytes:"" length:1]; reg_set(@"R6EdgegapRunning", REG_SZ, v); }
    else reg_delete(@"R6EdgegapRunning");
    reg_save(path, &e);
}
static void prepare_online(void)                                  /* at start-up: a host's code is made once, then kept */
{
    if (rows[@"host_code"] && !valid_code(canon(values[@"host_code"]))) values[@"host_code"] = pretty(new_code());
    NSDictionary *sec = eg_secrets_read(secrets_path());
    if (rows[@"lobby_pass"]) values[@"lobby_pass"] = sec[@"passphrase"] ?: @"";
    if (rows[@"eg_token"]) values[@"eg_token"] = sec[@"token"] ?: @"";
    relay_running = read_running();
    if (relay_running && [values[@"eg_token"] length] && !getenv("DS_LAUNCHER_SHOT")) {   /* forget it once Edgegap says it has stopped */
        NSString *rid = relay_running[@"request_id"], *token = values[@"eg_token"];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            NSString *e = nil; NSDictionary *st = eg_status(token, rid, &e);
            if (st && [eg_state(st) isEqualToString:@"gone"]) dispatch_async(dispatch_get_main_queue(), ^{ if ([relay_running[@"request_id"] isEqual:rid]) save_running(nil); });
        });
    }
    refresh_top();
}
static void save_secrets(void)                                    /* the passphrase and token, outside the game's files */
{
    NSDictionary *now = eg_secrets_read(secrets_path());
    NSString *pass = values[@"lobby_pass"] ?: @"", *tok = values[@"eg_token"] ?: @"";
    if ([now[@"passphrase"] ?: @"" isEqualToString:pass] && [now[@"token"] ?: @"" isEqualToString:tok]) return;
    eg_secrets_write(secrets_path(), @{@"passphrase": pass, @"token": tok});
}
static NSString *online_check(void)                               /* nil, or what is wrong with the room settings */
{
    NSString *mode = values[@"online_mode"] ?: @"off", *from = values[@"relay_from"] ?: @"fly";
    if (!rows[@"online_mode"] || [mode isEqualToString:@"off"]) return nil;
    BOOL lobby = [from isEqualToString:@"lobby"], own = [from isEqualToString:@"account"] && [mode isEqualToString:@"host"];
    NSString *relay = [values[@"relay_server"] ?: @"" stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    if (lobby && (!eg_trim(values[@"lobby_url"]).length || !eg_trim(values[@"lobby_pass"]).length)) return @"Enter your lobby's address and passphrase under Online.";
    if (own && !eg_trim(values[@"eg_token"]).length) return @"Paste your Edgegap API token under Online.";
    if (!lobby && !own && !relay.length) return @"Enter the relay address under Online (Relay).";
    if ([from isEqualToString:@"edgegap"] && ![relay containsString:@":"]) return @"An Edgegap relay's address has its port, like name.pr.edgegap.net:31504.";
    NSString *code = canon(values[[mode isEqualToString:@"host"] ? @"host_code" : @"join_code"]);
    if ([mode isEqualToString:@"join"] && !code.length && lobby) return nil;        /* the lobby knows the host's room */
    if ([mode isEqualToString:@"join"] && !code.length) return @"Enter the host's room code.";
    if (!valid_code(code)) return [NSString stringWithFormat:@"A room code is %d letters and digits (no vowels, and no 0, 1 or 5), like %@.", CODE_LEN, pretty(@"K7QM4X")];
    return nil;
}
/* after the rows are written, before the file is saved: with a room, the options relay play needs (everything over the
 * one TCP connection; no UDP game list, no router mapping; a joiner's Manual Join at its bridge), each player's own
 * value saved first, once; with Play Online off, the saved values back */
static void apply_online_registry(void)
{
    if (!rows[@"online_mode"]) return;
    NSString *mode = values[@"online_mode"] ?: @"off";
    NSDictionary *always = @{@"MultiplayerBehindFirewall": @"TRUE", @"R6CoopOnline": @"FALSE", @"R6CoopRouter": @"FALSE"};
    NSDictionary *join = @{@"MultiplayerManualHostAddress": @"127.0.0.1", @"MultiplayerManualJoinPort": LOCAL_PORT};
    NSMutableDictionary *forced = [NSMutableDictionary dictionary];
    if (![mode isEqualToString:@"off"]) { [forced addEntriesFromDictionary:always]; if ([mode isEqualToString:@"join"]) [forced addEntriesFromDictionary:join]; }
    for (NSString *name in [always.allKeys arrayByAddingObjectsFromArray:join.allKeys]) {
        uint32_t st, ct; NSData *sd, *cd; BOOL saved = reg_get([SAVED stringByAppendingString:name], &st, &sd);
        if (forced[name]) {
            if (!saved) { if (reg_get(name, &ct, &cd)) reg_set([SAVED stringByAppendingString:name], ct, cd); else reg_set([SAVED stringByAppendingString:name], 0, [NSData data]); }
            NSMutableData *v = [latin1(forced[name]) mutableCopy]; [v appendBytes:"" length:1]; reg_set(name, REG_SZ, v);
        } else if (saved) {                                       /* not forced now: the player's own value back */
            if (st == 0) reg_delete(name); else reg_set(name, st, sd);
            reg_delete([SAVED stringByAppendingString:name]);
        }
    }
}
/* what the relay compares between host and joiners: the mod's RainbowSix.exe, the same file on every platform (never
 * the Mac's own binary): the first 16 hex digits of its SHA-256 */
static NSString *build_id(void)
{
    NSData *d = r6_launcher_exe ? [NSData dataWithContentsOfFile:@(r6_launcher_exe) options:NSDataReadingMappedIfSafe error:nil] : nil;
    if (!d) return @"unknown";
    uint8_t h[CC_SHA256_DIGEST_LENGTH]; CC_SHA256(d.bytes, (CC_LONG)d.length, h);
    NSMutableString *s = [NSMutableString string]; for (int k = 0; k < 8; k++) [s appendFormat:@"%02x", h[k]];
    return s;
}
/* Play: the runtime's relay settings (relay.c), none with Play Online off */
static void relay_env(NSString *data)
{
    for (NSString *n in @[@"R6_RELAY", @"R6_ROOM", @"R6_RELAY_CODE", @"R6_RELAY_NAME", @"R6_RELAY_BUILD", @"R6_RELAY_STATUS", @"R6_RELAY_LOCAL_PORT"]) unsetenv(n.UTF8String);
    NSString *mode = values[@"online_mode"] ?: @"off";
    if (!rows[@"online_mode"] || [mode isEqualToString:@"off"]) return;
    setenv("R6_RELAY", (relay_resolved ?: [values[@"relay_server"] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet]).UTF8String, 1);
    setenv("R6_RELAY_BUILD", build_id().UTF8String, 1);
    setenv("R6_RELAY_NAME", ([values[@"player_name"] length] ? values[@"player_name"] : @"player").UTF8String, 1);
    setenv("R6_RELAY_STATUS", [data stringByAppendingPathComponent:@"relay-status.txt"].UTF8String, 1);
    {   /* the crash log keeps the relay and the lobby out of a report (crash_log.m) */
        NSMutableArray *priv = [NSMutableArray array];
        for (NSString *addr in @[@(getenv("R6_RELAY") ?: ""), eg_trim(values[@"relay_server"]), eg_trim(values[@"lobby_url"])]) {
            if (!addr.length) continue;
            [priv addObject:addr];
            NSString *h = [addr containsString:@"://"] ? [NSURL URLWithString:addr].host : [addr componentsSeparatedByString:@":"].firstObject;
            if (h.length && ![h isEqualToString:@"localhost"] && ![h hasPrefix:@"127."]) [priv addObject:h];
        }
        setenv("CRASHLOG_PRIVATE", [priv componentsJoinedByString:@"\n"].UTF8String, 1);
    }
    if ([mode isEqualToString:@"host"]) { setenv("R6_ROOM", "host", 1); setenv("R6_RELAY_CODE", canon(values[@"host_code"]).UTF8String, 1); }
    else { setenv("R6_ROOM", canon(canon(values[@"join_code"]).length ? values[@"join_code"] : code_resolved).UTF8String, 1); setenv("R6_RELAY_LOCAL_PORT", LOCAL_PORT.UTF8String, 1); }
}
/* Play with the lobby or the player's own account: the relay's address (and, for a joiner with no code typed, the host's
 * room from the lobby). Blocks (a background queue, or a test); progress(sentence) as it goes. YES, or NO and *err. */
static BOOL resolve_relay(BOOL (^cancelled)(void), void (^progress)(NSString *), NSString **rid_out, NSString **err)
{
    NSString *mode = values[@"online_mode"] ?: @"off", *from = values[@"relay_from"] ?: @"fly";
    relay_resolved = code_resolved = nil;
    if ([mode isEqualToString:@"off"]) return YES;
    NSString *url = eg_trim(values[@"lobby_url"]), *pass = eg_trim(values[@"lobby_pass"]);
    if ([from isEqualToString:@"lobby"]) {
        NSDictionary *s;
        if ([mode isEqualToString:@"host"]) {
            progress(@"Asking the lobby for a relay");
            if (!(s = eg_lobby_start(url, pass, EDGEGAP_GAME, canon(values[@"host_code"]), err))) return NO;
            if (![s[@"status"] isEqual:@"ready"]) progress(@"The lobby is starting a relay near you");
        } else {
            progress(@"Asking the lobby where the relay is");
            if (!(s = eg_lobby_session(url, pass, EDGEGAP_GAME, err))) { if (!*err) *err = @"No relay is running at the lobby yet. The host plays first."; return NO; }
            if (![s[@"status"] isEqual:@"ready"]) progress(@"The host's relay is still starting");
        }
        if (!(s = eg_lobby_wait(url, pass, EDGEGAP_GAME, 600, cancelled, err))) return NO;
        relay_resolved = s[@"address"]; code_resolved = [s[@"code"] isKindOfClass:NSString.class] ? s[@"code"] : nil;
        if ([mode isEqualToString:@"join"] && !canon(values[@"join_code"]).length && !valid_code(canon(code_resolved))) {
            *err = @"The lobby doesn't know the host's room code. Type it under Room Code."; return NO;
        }
        return YES;
    }
    if ([from isEqualToString:@"account"] && [mode isEqualToString:@"host"]) {
        NSString *token = eg_trim(values[@"eg_token"]), *app = eg_trim(values[@"eg_app"]), *ver = eg_trim(values[@"eg_version"]);
        progress(@"Finding your public address");
        NSString *ip = eg_public_ip(err); if (!ip) return NO;
        progress(@"Asking Edgegap for a relay near you");
        NSString *rid = eg_deploy(token, app.length ? app : @"rainbow-six-relay", ver.length ? ver : @"v1", @[ip], @[@"rainbow-six", @"launcher"], err);
        if (!rid) return NO;
        if (rid_out) *rid_out = rid;
        progress(@"Edgegap is starting your relay");
        NSDictionary *st = eg_wait_ready(token, rid, 600, cancelled, err); if (!st) return NO;
        NSDictionary *ep = eg_endpoint(st, @"gameport", err); if (!ep) return NO;
        relay_resolved = ep[@"address"];
        NSDictionary *run = @{@"request_id": rid, @"address": ep[@"address"], @"location": ep[@"location"] ?: @""};
        if ([NSThread isMainThread]) save_running(run); else dispatch_sync(dispatch_get_main_queue(), ^{ save_running(run); });
        return YES;
    }
    return YES;
}
/* Quitting the launcher, or the game ending, with a relay running on the player's own account: offer to stop it. */
static void offer_stop_relay(void)
{
    if (!relay_running || getenv("DS_LAUNCHER_SHOT") || getenv("DS_LAUNCHER_PLAY") || getenv("DS_TEST")) return;
    NSString *where = [relay_running[@"location"] length] ? relay_running[@"location"] : relay_running[@"address"];
    NSAlert *a = [NSAlert new];
    a.messageText = [NSString stringWithFormat:@"Your Edgegap relay (%@) is still running, and Edgegap bills it while it runs.", where];
    a.informativeText = @"Stop it now? If friends are still in a room on it, keep it: it stops itself once nobody has been on it for ten minutes.";
    [a addButtonWithTitle:@"Stop It"]; [a addButtonWithTitle:@"Keep It Running"];
    [NSApp activateIgnoringOtherApps:YES];
    if ([a runModal] != NSAlertFirstButtonReturn) return;
    NSString *e = nil;
    if (eg_stop(eg_trim(values[@"eg_token"]), relay_running[@"request_id"], &e)) { save_running(nil); return; }
    NSAlert *f = [NSAlert new]; f.messageText = @"Edgegap didn't stop your relay";
    f.informativeText = [NSString stringWithFormat:@"%@\n\nStop it in Edgegap's dashboard (deployment %@).", e ?: @"", relay_running[@"request_id"]];
    [f runModal];
}

/* reads r6coop-launcher.json: the game folder's, else a copy in the app; NO when there is none (or it can't be read) */
static BOOL load_spec(NSString *game)
{
    NSData *d = nil;
    for (NSString *p in @[[game stringByAppendingPathComponent:@"r6coop-launcher.json"], [NSBundle.mainBundle.resourcePath ?: @"" stringByAppendingPathComponent:@"r6coop-launcher.json"]])
        if ((d = [NSData dataWithContentsOfFile:p])) break;
    NSDictionary *s = d ? dict([NSJSONSerialization JSONObjectWithData:d options:0 error:nil]) : @{};
    if (!s.count) return NO;
    for (id r in arr(s[@"rows"])) if (str(dict(r)[@"id"]) && !rows[str(r[@"id"])]) { rows[str(r[@"id"])] = r; [row_order addObject:str(r[@"id"])]; }
    for (id t in arr(s[@"actions"])) if ([dict(t)[@"id"] isKindOfClass:NSNumber.class]) actions = [actions arrayByAddingObject:t];
    for (NSString *n in dict(s[@"layouts"])) {
        NSArray *l = arr(s[@"layouts"][n]); if (l.count != KMP_N) continue;
        NSMutableData *t = [NSMutableData dataWithLength:KMP_N]; for (NSUInteger k = 0; k < KMP_N; k++) ((uint8_t *)t.mutableBytes)[k] = (uint8_t)[str(l[k]) intValue];
        layouts[n] = t;
    }
    NSDictionary *kd = dict(s[@"keys"]);
    for (NSString *c in kd) {
        NSDictionary *k = dict(kd[c]); int code = c.intValue; if (code <= 0 || code > 255) continue;
        key_names[@(code)] = str(k[@"name"]) ?: [NSString stringWithFormat:@"#%02x", code];
        if ([k[@"vk"] isKindOfClass:NSNumber.class]) vk_to_code[k[@"vk"]] = @(code);
    }
    mouse = dict(s[@"mouse"]); version = str(s[@"version"]) ?: @"";
    if ([str(s[@"kmp_file"]) lastPathComponent].length && ![[str(s[@"kmp_file"]) lastPathComponent] hasPrefix:@"."]) kmp_file = [str(s[@"kmp_file"]) lastPathComponent];   /* a name only: never outside the folder */
    NSMutableArray *t = [NSMutableArray array];
    for (id rid in arr(s[@"top"])) if (rows[str(rid) ?: @""] && ([str(rows[rid][@"type"]) isEqualToString:@"controls"] ? layouts.count > 0 : YES)) [t addObject:rid];
    top_ids = t;
    NSMutableArray *g = [NSMutableArray array];
    for (id gd in arr(s[@"groups"])) {
        NSMutableArray *ids = [NSMutableArray array]; for (id rid in arr(dict(gd)[@"rows"])) if (rows[str(rid) ?: @""]) [ids addObject:rid];
        BOOL guide = [dict(gd)[@"guide"] boolValue];
        if (guide && !actions.count) continue;
        [g addObject:@{@"title": str(dict(gd)[@"title"]) ?: @"", @"rows": ids, @"guide": @(guide)}];
    }
    groups = g;
    return YES;
}

// ---------------------------------------------------------------- the view
enum { W = 980, H = 700, BANNER = 200, ROW_X = 48, ROW_W = 588, ROW_H = 46, LINE = 19 };   /* (the portrait to the rows' right) */
enum { HIT_NONE = -1, HIT_QUIT = 1000, HIT_PLAY = 1001, HIT_ROW = 2000, HIT_GROUP = 3000, HIT_ACTION = 4000 };
static NSColor *rgb(int r, int g, int b) { return [NSColor colorWithSRGBRed:r / 255.0 green:g / 255.0 blue:b / 255.0 alpha:1]; }
#define TEAL rgb(46, 196, 196)
#define TEAL_DIM rgb(24, 110, 112)
#define TEXT rgb(214, 236, 236)
#define NOTE rgb(120, 160, 160)
#define ACCENT rgb(255, 214, 58)
#define BG rgb(6, 12, 14)
#define PANEL [NSColor colorWithSRGBRed:10 / 255.0 green:26 / 255.0 blue:30 / 255.0 alpha:0.86]       /* (translucent over the backdrop) */
#define PANEL_HOT [NSColor colorWithSRGBRed:16 / 255.0 green:42 / 255.0 blue:46 / 255.0 alpha:0.92]
/* the Linux window's Arial at 96 dpi: Qt's points are a third larger than AppKit's */
static NSFont *arial(CGFloat px, NSString *face) { return [NSFont fontWithName:face size:px] ?: [NSFont systemFontOfSize:px weight:NSFontWeightSemibold]; }
#define F_TITLE arial(40, @"Arial-Black")
#define F_BIG arial(17, @"Arial-BoldMT")
#define F_ROW arial(14.5, @"Arial-BoldMT")
#define F_SMALL arial(12, @"ArialMT")
/* the window's type: a condensed DIN for values (the planning screens' stencilled look), condensed Avenir for the rest */
static NSFont *face(NSArray<NSString *> *names, CGFloat px) { for (NSString *n in names) { NSFont *f = [NSFont fontWithName:n size:px]; if (f) return f; } return [NSFont systemFontOfSize:px weight:NSFontWeightSemibold]; }
#define F_DISP(px) face(@[@"DINCondensed-Bold", @"AvenirNextCondensed-Bold"], px)
#define F_LBL(px) face(@[@"AvenirNextCondensed-DemiBold", @"Arial-BoldMT"], px)
#define F_BODY(px) face(@[@"AvenirNextCondensed-Medium", @"ArialMT"], px)
#define RED rgb(212, 34, 34)
/* Rainbow's four teams, as the planning screens colour them */
static NSArray<NSColor *> *team_colors(void) { return @[rgb(214, 44, 40), rgb(64, 186, 92), rgb(232, 188, 60), rgb(64, 132, 232)]; }

static void ktext(NSString *s, NSFont *f, NSColor *c, CGFloat kern, NSRect r, NSTextAlignment al)   /* one line, centred on the rect's height, elided; letter-spaced */
{
    NSMutableParagraphStyle *ps = [NSMutableParagraphStyle new]; ps.alignment = al; ps.lineBreakMode = NSLineBreakByTruncatingTail;
    CGFloat h = ceil(f.ascender - f.descender);
    [s ?: @"" drawInRect:NSMakeRect(r.origin.x, r.origin.y + floor((r.size.height - h) / 2), r.size.width, h)
          withAttributes:@{NSFontAttributeName: f, NSForegroundColorAttributeName: c, NSParagraphStyleAttributeName: ps, NSKernAttributeName: @(kern)}];
}
static void draw_text(NSString *s, NSFont *f, NSColor *c, NSRect r, NSTextAlignment al) { ktext(s, f, c, 0, r, al); }
static void tri(NSPoint c, CGFloat s, BOOL right, NSColor *col)   /* the arrows of a row */
{
    CGFloat d = right ? 1 : -1; NSBezierPath *p = [NSBezierPath bezierPath];
    [p moveToPoint:NSMakePoint(c.x - d * s * 0.6, c.y - s)]; [p lineToPoint:NSMakePoint(c.x + d * s * 0.7, c.y)]; [p lineToPoint:NSMakePoint(c.x - d * s * 0.6, c.y + s)]; [p closePath];
    [col setFill]; [p fill];
}
/* corner brackets, like the game's own menus */
static void brackets(NSRect r, NSColor *c)
{
    [c setStroke]; NSBezierPath *p = [NSBezierPath bezierPath]; p.lineWidth = 1; CGFloat l = 10;
    CGFloat x0 = r.origin.x + 0.5, y0 = r.origin.y + 0.5, x1 = NSMaxX(r) - 0.5, y1 = NSMaxY(r) - 0.5;
    [p moveToPoint:NSMakePoint(x0, y0 + l)]; [p lineToPoint:NSMakePoint(x0, y0)]; [p lineToPoint:NSMakePoint(x0 + l, y0)];
    [p moveToPoint:NSMakePoint(x1 - l, y0)]; [p lineToPoint:NSMakePoint(x1, y0)]; [p lineToPoint:NSMakePoint(x1, y0 + l)];
    [p moveToPoint:NSMakePoint(x0, y1 - l)]; [p lineToPoint:NSMakePoint(x0, y1)]; [p lineToPoint:NSMakePoint(x0 + l, y1)];
    [p moveToPoint:NSMakePoint(x1 - l, y1)]; [p lineToPoint:NSMakePoint(x1, y1)]; [p lineToPoint:NSMakePoint(x1, y1 - l)];
    [p stroke];
}
static void fill(NSRect r, NSColor *c) { [c setFill]; NSRectFill(r); }

@interface DSLaunchView : NSView <NSTextFieldDelegate>
@property NSInteger open, focus, hover, bind, scroll;     /* the open group (-1 none); the action waiting for a key (-1 none) */
@property NSTextField *edit; @property NSString *editRid; @property CGFloat wheel;
@property NSImage *art, *logo, *portrait; @property BOOL logoHD; @property NSArray<NSImage *> *scenes; @property CGFloat portraitFy, portraitZ, portraitFx;
@property double t; @property NSMutableDictionary *cache;          /* the animation's clock; pictures drawn once */
@property (copy) void (^onPlay)(void); @property (copy) void (^onQuit)(void);
@end

@implementation DSLaunchView
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }
// ---- model
- (NSArray<NSString *> *)items { return self.open < 0 ? top_ids : visible_rows(groups[self.open][@"rows"]); }
- (BOOL)guide { return self.open >= 0 && [groups[self.open][@"guide"] boolValue]; }
- (NSInteger)perColumn { return ((NSInteger)self.guideBox.size.height - 34) / LINE; }
- (NSInteger)pages { NSInteger per = self.perColumn * 2; return MAX(1, ((NSInteger)actions.count + per - 1) / per); }
// ---- geometry (the Linux window's)
- (NSInteger)rowH   /* a panel's rows share the room between its title and the buttons: up to ROW_H tall, 4 apart */
{
    NSInteger n = (NSInteger)self.items.count;
    return self.open < 0 || !n ? ROW_H : MIN(ROW_H, ((H - 84) - (BANNER + 54)) / n - 4);
}
- (NSRect)rowRect:(NSInteger)k
{
    NSInteger h = self.rowH;
    return NSMakeRect(ROW_X, (self.open < 0 ? BANNER + 18 : BANNER + 54) + k * (h + (self.open < 0 ? 6 : 4)), ROW_W, h);
}
- (NSRect)groupRect:(NSInteger)g
{
    NSInteger y = BANNER + 18 + (NSInteger)top_ids.count * (ROW_H + 6) + 12;
    return NSMakeRect(ROW_X + (g % 2) * (ROW_W / 2 + 6), y + (g / 2) * 70, ROW_W / 2 - 6, 62);
}
- (NSRect)quitRect { return NSMakeRect(ROW_X, H - 70, 150, 48); }
- (NSRect)playRect { return NSMakeRect(W - ROW_X - 280, H - 70, 280, 48); }
- (NSRect)guideBox { return NSMakeRect(ROW_X, BANNER + 50, ROW_W, H - BANNER - 140); }
- (NSInteger)guideHit:(NSPoint)p
{
    NSRect b = self.guideBox; NSInteger per = self.perColumn, x0 = (NSInteger)b.origin.x + 12, y0 = (NSInteger)b.origin.y + 30, x = (NSInteger)p.x, y = (NSInteger)p.y;
    if (x < x0 || y < y0 || y >= y0 + per * LINE) return -1;
    NSInteger col = (x - x0) / ((NSInteger)b.size.width / 2), i = col * per + (y - y0) / LINE + self.scroll * per * 2;
    return col <= 1 && i < (NSInteger)actions.count ? i : -1;
}
- (NSInteger)hit:(NSPoint)p
{
    if (NSPointInRect(p, self.quitRect)) return HIT_QUIT;
    if (NSPointInRect(p, self.playRect)) return HIT_PLAY;
    if (self.guide) { NSInteger a = [self guideHit:p]; return a >= 0 ? HIT_ACTION + a : HIT_NONE; }
    NSInteger h = HIT_NONE;
    for (NSInteger k = 0; k < (NSInteger)self.items.count; k++) if (NSPointInRect(p, [self rowRect:k])) h = HIT_ROW + k;
    if (self.open < 0) for (NSInteger g = 0; g < (NSInteger)groups.count; g++) if (NSPointInRect(p, [self groupRect:g])) h = HIT_GROUP + g;
    return h;
}
// ---- drawing
- (void)plate:(NSRect)r hot:(BOOL)hot   /* a panel: dark teal glass, a lit top edge, the menus' brackets; a red tab when chosen */
{
    [[[NSGradient alloc] initWithStartingColor:[NSColor colorWithSRGBRed:15 / 255.0 green:36 / 255.0 blue:40 / 255.0 alpha:hot ? 0.95 : 0.86]
                                   endingColor:[NSColor colorWithSRGBRed:5 / 255.0 green:13 / 255.0 blue:15 / 255.0 alpha:hot ? 0.95 : 0.86]] drawInRect:r angle:-90];
    [[TEAL_DIM colorWithAlphaComponent:hot ? 0.95 : 0.5] setStroke]; NSBezierPath *b = [NSBezierPath bezierPathWithRect:NSInsetRect(r, 0.5, 0.5)]; b.lineWidth = 1; [b stroke];
    [[NSColor colorWithWhite:1 alpha:hot ? 0.10 : 0.05] setFill]; NSRectFillUsingOperation(NSMakeRect(r.origin.x + 1, r.origin.y + 1, r.size.width - 2, 1), NSCompositingOperationSourceOver);
    brackets(NSInsetRect(r, -2, -2), hot ? TEAL : [TEAL_DIM colorWithAlphaComponent:0.7]);
    if (hot) fill(NSMakeRect(r.origin.x + 1, r.origin.y + 7, 3, r.size.height - 14), RED);
}
- (NSString *)playNote   /* under Play: how the game will be played */
{
    NSString *m = values[@"online_mode"];
    return [m isEqual:@"host"] ? @"HOST A ROOM" : [m isEqual:@"join"] ? @"JOIN A ROOM" : have_spec ? @"CAMPAIGN · LAN" : @"THE GAME";
}
- (void)drawButton:(NSRect)r title:(NSString *)title primary:(BOOL)primary hot:(BOOL)hot
{
    if (!primary) {
        [self plate:r hot:hot];
        ktext(title, F_DISP(21), hot ? NSColor.whiteColor : TEXT, 3, NSMakeRect(r.origin.x, r.origin.y + 3, r.size.width, r.size.height - 2), NSTextAlignmentCenter);
        return;
    }
    NSShadow *g = [NSShadow new]; g.shadowColor = [RED colorWithAlphaComponent:hot ? 0.7 : 0.45]; g.shadowBlurRadius = hot ? 18 : 12;
    [NSGraphicsContext saveGraphicsState]; [g set]; fill(r, rgb(120, 12, 14)); [NSGraphicsContext restoreGraphicsState];
    [[[NSGradient alloc] initWithStartingColor:hot ? rgb(236, 52, 48) : rgb(210, 34, 34) endingColor:hot ? rgb(150, 18, 20) : rgb(128, 12, 16)] drawInRect:r angle:-90];
    [[NSColor colorWithWhite:1 alpha:0.18] setFill]; NSRectFillUsingOperation(NSMakeRect(r.origin.x + 1, r.origin.y + 1, r.size.width - 2, 1), NSCompositingOperationSourceOver);
    [rgb(255, 120, 110) setStroke]; NSBezierPath *b = [NSBezierPath bezierPathWithRect:NSInsetRect(r, 0.5, 0.5)]; b.lineWidth = 1; [b stroke];
    CGFloat split = r.origin.x + r.size.width * 0.58;
    tri(NSMakePoint(r.origin.x + 34, NSMidY(r)), 9, YES, NSColor.whiteColor);
    ktext(title, F_DISP(27), NSColor.whiteColor, 4, NSMakeRect(r.origin.x + 48, r.origin.y + 4, split - r.origin.x - 56, r.size.height - 2), NSTextAlignmentCenter);
    fill(NSMakeRect(split, r.origin.y + 10, 1, r.size.height - 20), [NSColor colorWithWhite:1 alpha:0.45]);
    ktext(self.playNote, F_LBL(11.5), [NSColor colorWithWhite:1 alpha:0.9], 1.6, NSMakeRect(split + 8, r.origin.y, NSMaxX(r) - split - 14, r.size.height), NSTextAlignmentCenter);
}
- (void)drawRow:(NSInteger)k
{
    NSString *rid = self.items[k]; NSRect r = [self rowRect:k]; BOOL hot = self.focus == k || self.hover == HIT_ROW + k;
    [self plate:r hot:hot];
    CGFloat h = r.size.height, x = r.origin.x, top = r.origin.y + floor((h - 40) / 2);
    BOOL text = [str(rows[rid][@"type"]) isEqualToString:@"text"]; CGFloat vw = r.size.width - 220 - (text ? 24 : 82);
    ktext([str(rows[rid][@"label"]) uppercaseString], F_LBL(12.5), hot ? TEXT : NOTE, 1.5, NSMakeRect(x + 16, r.origin.y, 196, h), NSTextAlignmentLeft);
    NSString *val, *note; row_label(rid, &val, &note);
    BOOL tight = h < 44;                                              /* a panel's many rows: smaller type */
    NSRect vr = !note.length ? NSMakeRect(x + 220, r.origin.y + 2, vw, h) : tight ? NSMakeRect(x + 220, r.origin.y + 2, vw, h * 0.52) : NSMakeRect(x + 220, top + 1, vw, 22);
    if (![self.editRid isEqualToString:rid]) draw_text(val, F_DISP(tight ? 16 : 19), hot ? NSColor.whiteColor : TEXT, vr, NSTextAlignmentLeft);
    else { [TEAL setStroke]; NSBezierPath *b = [NSBezierPath bezierPathWithRect:NSInsetRect(self.edit.frame, -1.5, -1.5)]; b.lineWidth = 1; [b stroke]; }
    draw_text(note, F_BODY(tight ? 11 : 12.5), NOTE, tight ? NSMakeRect(x + 220, r.origin.y + h * 0.52, vw, h * 0.42) : NSMakeRect(x + 220, top + 23, vw, 16), NSTextAlignmentLeft);
    if ([str(rows[rid][@"type"]) isEqualToString:@"action"]) ktext(@"STOP", F_LBL(10), hot ? RED : TEAL_DIM, 1.5, NSMakeRect(NSMaxX(r) - 52, r.origin.y, 40, h), NSTextAlignmentRight);
    else if (!text) {
        NSColor *ac = hot ? TEAL : TEAL_DIM; CGFloat cy = NSMidY(r) + 4;
        tri(NSMakePoint(NSMaxX(r) - 62, cy), 6, NO, ac); tri(NSMakePoint(NSMaxX(r) - 22, cy), 6, YES, ac);
        NSInteger n = (NSInteger)choices(rid).count, sel = choice_index(rid);      /* the choices as lights (a few of them) */
        if (n >= 2 && n <= 6) for (NSInteger i = 0; i < n; i++)
            fill(NSMakeRect(NSMaxX(r) - 42 - (n * 7 - 2) / 2.0 + i * 7, r.origin.y + 8, 4, 4), i == sel ? (hot ? RED : TEAL) : [TEAL_DIM colorWithAlphaComponent:0.55]);
    } else ktext(@"EDIT", F_LBL(10), TEAL_DIM, 1.5, NSMakeRect(NSMaxX(r) - 52, r.origin.y, 40, h), NSTextAlignmentRight);
}
- (void)drawGuide
{
    NSRect b = self.guideBox; [self plate:b hot:NO];
    NSString *lay = @{@"classic": @"Classic", @"modern": @"Modern", @"keyboard": @"Keyboard Only"}[layout_name()] ?: @"Custom";
    draw_text([NSString stringWithFormat:@"Layout: %@.  Click an action, then press a key or mouse button (Esc cancels, fn-Delete clears).", lay],
              F_BODY(12.5), NOTE, NSMakeRect(b.origin.x + 12, b.origin.y + 6, b.size.width - 24 - (self.pages > 1 ? 80 : 0), 18), NSTextAlignmentLeft);
    if (self.pages > 1) draw_text([NSString stringWithFormat:@"page %ld of %ld", (long)self.scroll + 1, (long)self.pages], F_SMALL, TEAL,
                                  NSMakeRect(NSMaxX(b) - 92, b.origin.y + 6, 80, 18), NSTextAlignmentRight);
    NSInteger per = self.perColumn; const uint8_t *km = keys.bytes; CGFloat cw = b.size.width / 2;
    for (NSInteger i = 0; i < (NSInteger)actions.count; i++) {
        NSInteger k = i - self.scroll * per * 2; if (k < 0 || k >= per * 2) continue;
        NSInteger col = k / per, line = k % per; CGFloat x = b.origin.x + 12 + col * cw, y = b.origin.y + 30 + line * LINE;
        int aid = [actions[i][@"id"] intValue]; NSMutableArray *bound = [NSMutableArray array];
        for (int c = 0; c < 256; c++) if (km[1 + c] == aid) [bound addObject:key_names[@(c)] ?: [NSString stringWithFormat:@"#%02x", c]];
        BOOL binding = self.bind == i;
        NSString *s = binding ? @"press a key..." : bound.count ? [bound componentsJoinedByString:@", "] : @"-";
        draw_text(str(actions[i][@"name"]), F_BODY(13), binding ? ACCENT : self.hover == HIT_ACTION + i ? TEXT : NOTE, NSMakeRect(x, y, 182, LINE), NSTextAlignmentLeft);
        draw_text(s, F_DISP(14), binding ? ACCENT : TEXT, NSMakeRect(x + 186, y, cw - 24 - 186, LINE), NSTextAlignmentLeft);   /* Linux: 210 / 214; room for "RIGHT MOUSE" */
    }
}
// ---- the moving part (see the top of the file)
static double hash01(double x) { double s = sin(x * 12.9898) * 43758.5453; return s - floor(s); }
static NSImage *offscreen(NSSize size, CGFloat scale, void (^draw)(void))
{
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:(NSInteger)ceil(size.width * scale) pixelsHigh:(NSInteger)ceil(size.height * scale)
                                                                 bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSCalibratedRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
    rep = [rep bitmapImageRepByRetaggingWithColorSpace:NSColorSpace.sRGBColorSpace] ?: rep;
    rep.size = size;
    CGContextRef cg = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep].CGContext;
    [NSGraphicsContext saveGraphicsState];
    CGContextTranslateCTM(cg, 0, size.height); CGContextScaleCTM(cg, 1, -1);
    [NSGraphicsContext setCurrentContext:[NSGraphicsContext graphicsContextWithCGContext:cg flipped:YES]];
    draw();
    [NSGraphicsContext restoreGraphicsState];
    NSImage *img = [[NSImage alloc] initWithSize:size]; [img addRepresentation:rep];
    return img;
}
static void draw_fill_z(NSImage *img, NSRect r, CGFloat alpha, CGFloat z, CGFloat fx, CGFloat fy, NSImageInterpolation q)
{
    if (!img) return; NSSize s = img.size; if (s.width <= 0 || s.height <= 0) return;
    CGFloat k = MAX(r.size.width / s.width, r.size.height / s.height) * z, w = r.size.width / k, h = r.size.height / k;
    [img drawInRect:r fromRect:NSMakeRect((s.width - w) * fx, (s.height - h) * (1 - fy), w, h) operation:NSCompositingOperationSourceOver fraction:alpha respectFlipped:YES hints:@{NSImageHintInterpolation: @(q)}];
}
- (CGFloat)scale { return self.window ? self.window.backingScaleFactor : 2; }
- (NSRect)portraitRect { return NSMakeRect(W - ROW_X - 280, BANNER + 18, 280, H - 84 - BANNER - 30); }
- (NSRect)statusRect { return NSMakeRect(W - ROW_X - 280, 22, 280, 150); }   /* the teams' board, over the portrait */
- (NSImage *)sprite:(NSString *)key colors:(NSArray<NSColor *> *)cols
{
    NSImage *c = self.cache[key]; if (c) return c;
    c = offscreen(NSMakeSize(128, 128), 1, ^{ [[[NSGradient alloc] initWithColors:cols] drawFromCenter:NSMakePoint(64, 64) radius:0 toCenter:NSMakePoint(64, 64) radius:64 options:0]; });
    self.cache[key] = c; return c;
}
static void draw_sprite(NSImage *img, NSPoint c, CGFloat rx, CGFloat ry, CGFloat alpha)
{
    if (alpha <= 0.002) return;
    [img drawInRect:NSMakeRect(c.x - rx, c.y - ry, 2 * rx, 2 * ry) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:MIN(1, alpha) respectFlipped:YES hints:@{NSImageHintInterpolation: @(NSImageInterpolationLow)}];
}
- (void)backdrop
{
    NSArray<NSImage *> *sc = self.scenes; NSUInteger n = sc.count; NSRect b = self.bounds; if (!n) return; double tt = MAX(0.0, self.t);
    double per = 8.0, fadeT = 1.6;
    void (^slide)(NSUInteger, double, CGFloat) = ^(NSUInteger j, double local, CGFloat a) {
        double p = local / (per + fadeT); CGFloat dir = (j % 2) ? 1 : -1;
        draw_fill_z(sc[j % n], b, a, (CGFloat)(1.04 + 0.07 * p), (CGFloat)(0.5 + dir * 0.10 * (p - 0.5)), (CGFloat)(0.45 + 0.05 * (p - 0.5)), NSImageInterpolationMedium);
    };
    if (n == 1) { draw_fill_z(sc[0], b, 1, (CGFloat)(1.08 + 0.035 * sin(tt * 0.11)), (CGFloat)(0.5 + 0.06 * sin(tt * 0.07)), 0.45, NSImageInterpolationMedium); return; }
    NSUInteger k = (NSUInteger)(tt / per); double local = tt - (double)k * per;
    if (local < fadeT && k > 0) { slide(k - 1, local + per, 1); slide(k, local, (CGFloat)(local / fadeT)); }
    else slide(k, local, 1);
}
- (NSImage *)gradeImage   /* drawn once: the banner lighter, the rows' side dark, the edges darker */
{
    NSImage *c = self.cache[@"grade"]; if (c) return c;
    NSRect b = self.bounds;
    c = offscreen(b.size, 1, ^{
        [[NSColor colorWithSRGBRed:0.02 green:0.10 blue:0.11 alpha:0.18] setFill]; NSRectFillUsingOperation(b, NSCompositingOperationSourceOver);
        NSGradient *down = [[NSGradient alloc] initWithColorsAndLocations:[NSColor colorWithSRGBRed:0.01 green:0.03 blue:0.04 alpha:0.10], 0.0, [NSColor colorWithSRGBRed:0.01 green:0.03 blue:0.04 alpha:0.18], 0.24,
                            [NSColor colorWithSRGBRed:0.01 green:0.03 blue:0.04 alpha:0.62], 0.36, [NSColor colorWithSRGBRed:0.01 green:0.03 blue:0.04 alpha:0.80], 0.86, [NSColor colorWithSRGBRed:0.01 green:0.03 blue:0.04 alpha:0.93], 1.0, nil];
        [down drawInRect:b angle:-90];
        NSGradient *side = [[NSGradient alloc] initWithColorsAndLocations:[NSColor colorWithWhite:0 alpha:0.65], 0.0, [NSColor colorWithWhite:0 alpha:0.30], 0.45, [NSColor colorWithWhite:0 alpha:0.0], 0.8, nil];
        [side drawInRect:NSMakeRect(0, 0, W, BANNER) angle:0];
    });
    self.cache[@"grade"] = c; return c;
}
static uint64_t fnv(const void *p, size_t n, uint64_t h)   /* a hash of every byte (NSString's and NSData's own hashes look only at their ends) */
{
    const uint8_t *b = p; for (size_t i = 0; i < n; i++) { h ^= b[i]; h *= 1099511628211ull; } return h;
}
- (NSString *)signature   /* what the still part shows: when it changes, the still part is drawn again */
{
    uint64_t h = 14695981039346656037ull;
    for (NSString *k in [values.allKeys sortedArrayUsingSelector:@selector(compare:)]) { NSData *d = [[NSString stringWithFormat:@"%@=%@;", k, values[k]] dataUsingEncoding:NSUTF8StringEncoding]; h = fnv(d.bytes, d.length, h); }
    h = fnv(keys.bytes, keys.length, h);
    return [NSString stringWithFormat:@"%ld|%ld|%ld|%ld|%ld|%@|%llx|%.0f|%@", (long)self.open, (long)self.focus, (long)self.hover, (long)self.bind, (long)self.scroll,
            self.editRid ?: @"", (unsigned long long)h, self.scale, [top_ids componentsJoinedByString:@","]];
}
static int frames_drawn;
- (void)drawRect:(NSRect)dirty
{
    NSRect b = self.bounds; double T = self.t; frames_drawn++;
    if (!self.cache) self.cache = [NSMutableDictionary dictionary];
    if (![self.cache[@"scale"] isEqual:@(self.scale)]) { [self.cache removeAllObjects]; self.cache[@"scale"] = @(self.scale); }
    fill(b, BG);
    [self backdrop];
    [self.gradeImage drawInRect:b fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:@{NSImageHintInterpolation: @(NSImageInterpolationLow)}];
    /* dust drifting; far shots flashing behind the banner; a glow behind the title */
    NSImage *glow = [self sprite:@"glow" colors:@[[NSColor colorWithSRGBRed:0.85 green:0.10 blue:0.08 alpha:0.55], [NSColor colorWithSRGBRed:0.45 green:0.02 blue:0.02 alpha:0.15], [NSColor colorWithWhite:0 alpha:0]]];
    draw_sprite(glow, NSMakePoint(200, 105), 260, 110, 0.35 + 0.12 * sin(T * 1.4));
    NSImage *flash = [self sprite:@"flash" colors:@[[NSColor colorWithSRGBRed:1 green:0.85 blue:0.6 alpha:1], [NSColor colorWithSRGBRed:0.95 green:0.45 blue:0.1 alpha:0.35], [NSColor colorWithWhite:0 alpha:0]]];
    for (int i = 0; i < 3; i++) {
        double period = 4.6 + 1.8 * i, ph = fmod(T + i * 1.7, period), k = floor((T + i * 1.7) / period); if (ph > 0.6) continue;
        double a = ph < 0.05 ? ph / 0.05 : pow(1 - (ph - 0.05) / 0.55, 2);
        draw_sprite(flash, NSMakePoint(W * (0.40 + 0.55 * hash01(k * 3.7 + i)), BANNER * (0.35 + 0.5 * hash01(k * 1.9 + i))), 70 + 40 * hash01(k + i), 45, 0.30 * a);
    }
    for (int i = 0; i < 80; i++) {
        double sx = hash01(i * 1.618), sy = hash01(i * 2.414 + 7), sp = 0.35 + hash01(i * 0.577 + 3);
        double x = fmod(sx * (W + 60) - T * 14 * sp, W + 60); if (x < 0) x += W + 60; x -= 30;
        double y = fmod(sy * (H + 20) + T * 5 * sp + 6 * sin(T * 0.8 * sp + i), H + 20) - 10;
        [[NSColor colorWithSRGBRed:0.70 green:0.92 blue:0.92 alpha:0.06 + 0.14 * fabs(sin(T * 0.6 * sp + i))] setFill]; CGFloat r = (CGFloat)(0.5 + 0.9 * sp);
        NSRectFillUsingOperation(NSMakeRect(x - r, y - r * 0.7, r * 2.2, r * 1.4), NSCompositingOperationSourceOver);
    }
    {   /* the planning map: a faint grid, and a team's route drawing itself waypoint by waypoint, then fading */
        NSImage *grid = self.cache[@"grid"];
        if (!grid) { grid = offscreen(b.size, 1, ^{ [[TEAL colorWithAlphaComponent:0.045] setFill];
                         for (CGFloat gx = 0; gx < W; gx += 28) NSRectFillUsingOperation(NSMakeRect(gx, 0, 1, H), NSCompositingOperationSourceOver);
                         for (CGFloat gy = 0; gy < H; gy += 28) NSRectFillUsingOperation(NSMakeRect(0, gy, W, 1), NSCompositingOperationSourceOver);
                     });
                     self.cache[@"grid"] = grid; }
        [grid drawInRect:b fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
    }
    if (self.open < 0) {   /* beside the Key Guide: the teams' radio log, typed a line at a time (a display, not a control) */
        static NSString *const LOG[] = {@"0347Z  RED TEAM IN POSITION, WEST STAIRWELL", @"0348Z  GREEN TEAM HOLDING AT ALPHA", @"0349Z  GOLD TEAM: NO CONTACT, SECOND FLOOR",
                                        @"0350Z  BLUE TEAM ON THE ROOF", @"0351Z  ALL TEAMS STANDING BY FOR GO CODE", @"0352Z  GO CODE ALPHA. MOVE."};
        const int nl = 6, shown = 4; double per = 2.6, cyc = per * nl; double tt = fmod(T, cyc); int cur = (int)(tt / per); double in = tt - cur * per;
        NSFont *mono = [NSFont fontWithName:@"Menlo" size:10.5] ?: [NSFont monospacedSystemFontOfSize:10.5 weight:NSFontWeightRegular];
        CGFloat x0 = 0.37 * W, y0 = 0.785 * H;
        if (self.open < 0 && groups.count) y0 = MAX(y0, NSMaxY([self groupRect:(NSInteger)groups.count - 1]) + 40);   /* (below the groups' buttons) */
        ktext(@"RADIO LOG", F_LBL(9.5), [TEAL colorWithAlphaComponent:0.55], 2.2, NSMakeRect(x0, y0 - 18, 200, 12), NSTextAlignmentLeft);
        for (int k = 0; k < shown; k++) {
            int idx = cur - (shown - 1) + k; if (idx < 0) continue;
            NSString *line = LOG[idx % nl]; BOOL live = k == shown - 1;
            NSUInteger n = live ? MIN(line.length, (NSUInteger)MAX(0.0, in * 34)) : line.length;
            NSString *txt = [line substringToIndex:n];
            NSColor *c = live ? [TEAL colorWithAlphaComponent:0.95] : [TEAL colorWithAlphaComponent:0.35 + 0.12 * k];
            draw_text(txt, mono, c, NSMakeRect(x0, y0 + k * 15, 0.30 * W, 14), NSTextAlignmentLeft);
            if (live && (n < line.length || fmod(T, 0.8) < 0.4)) {
                CGFloat cw = [txt sizeWithAttributes:@{NSFontAttributeName: mono}].width;
                fill(NSMakeRect(x0 + cw + 1, y0 + k * 15 + 2, 6, 11), [TEAL colorWithAlphaComponent:0.9]);
            }
        }
    }
    /* the portrait (its frame is in the still part), a scan sweeping down it. With GOG's key art: the pistol's muzzle, his
     * face and the title's whole SIX framing them, at the art's own scale; a soft shadow round the edges keeps the eye
     * on his face */
    {
        NSRect in = NSInsetRect(self.portraitRect, 9, 9);
        [NSGraphicsContext saveGraphicsState]; NSRectClip(in); fill(in, BG);
        NSImage *pi = self.portrait;
        draw_fill_z(pi, in, 1, (CGFloat)(self.portraitZ + 0.015 * (0.5 + 0.5 * sin(T * 0.21))), (CGFloat)(self.portraitFx + 0.004 * sin(T * 0.13)), self.portraitFy, NSImageInterpolationHigh);
        if (self.logoHD) {   /* the shadow: clear on his face, deepening toward the edges and corners (no hard edge anywhere) */
            CGContextRef cg = NSGraphicsContext.currentContext.CGContext; CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
            CGFloat comps[] = {0.01, 0.03, 0.04, 0.0,  0.01, 0.03, 0.04, 0.30,  0.01, 0.03, 0.04, 0.78}, locs[] = {0.0, 0.55, 1.0};
            CGGradientRef gr = CGGradientCreateWithColorComponents(cs, comps, locs, 3);
            CGPoint c = CGPointMake(in.origin.x + in.size.width * 0.58, in.origin.y + in.size.height * 0.26);
            CGContextDrawRadialGradient(cg, gr, c, 0, c, in.size.height * 0.95, kCGGradientDrawsAfterEndLocation);
            CGGradientRelease(gr); CGColorSpaceRelease(cs);
        }
        double ph = fmod(T * 0.22, 1.0); CGFloat y = in.origin.y + ph * in.size.height;
        [[[NSGradient alloc] initWithColors:@[[TEAL colorWithAlphaComponent:0], [TEAL colorWithAlphaComponent:0.18], [TEAL colorWithAlphaComponent:0]]] drawInRect:NSMakeRect(in.origin.x, y - 28, in.size.width, 56) angle:90];
        [[NSColor colorWithWhite:0 alpha:0.12] setFill]; for (CGFloat ly = in.origin.y; ly < NSMaxY(in); ly += 3) NSRectFillUsingOperation(NSMakeRect(in.origin.x, ly, in.size.width, 1), NSCompositingOperationSourceOver);
        for (int i = 0; i < 140; i++) {                                 /* night vision's phosphor grain, alive */
            double gx = hash01(i * 1.37 + floor(T * 24) * 0.71), gy = hash01(i * 2.91 + floor(T * 24) * 1.13);
            [[NSColor colorWithSRGBRed:0.6 green:1 blue:0.6 alpha:0.10 + 0.12 * hash01(i + floor(T * 24))] setFill];
            NSRectFillUsingOperation(NSMakeRect(in.origin.x + gx * in.size.width, in.origin.y + gy * in.size.height, 1.2, 1.2), NSCompositingOperationSourceOver);
        }
        [[[NSGradient alloc] initWithColorsAndLocations:[NSColor colorWithWhite:0 alpha:0], 0.62, [NSColor colorWithSRGBRed:0.01 green:0.03 blue:0.04 alpha:0.92], 1.0, nil] drawInRect:in angle:90];
        {   /* the scope's reticle, settled on his face: it breathes a little, the range ticking */
            NSPoint c = NSMakePoint(in.origin.x + in.size.width * 0.60 + 2 * sin(T * 0.7), in.origin.y + in.size.height * 0.22 + 1.5 * sin(T * 0.9));
            CGFloat rr = 24 + 2 * sin(T * 1.3);
            [[TEAL colorWithAlphaComponent:0.55] setStroke]; NSBezierPath *rt = [NSBezierPath bezierPath]; rt.lineWidth = 1;
            [rt appendBezierPathWithOvalInRect:NSMakeRect(c.x - rr, c.y - rr, 2 * rr, 2 * rr)];
            for (int k = 0; k < 4; k++) { double a = k * M_PI / 2; [rt moveToPoint:NSMakePoint(c.x + cos(a) * (rr - 6), c.y + sin(a) * (rr - 6))]; [rt lineToPoint:NSMakePoint(c.x + cos(a) * (rr + 10), c.y + sin(a) * (rr + 10))]; }
            [rt stroke];
            ktext([NSString stringWithFormat:@"%03d M", 38 + (int)(3 * sin(T * 0.6))], F_LBL(9), [TEAL colorWithAlphaComponent:0.8], 1.4, NSMakeRect(c.x + rr + 4, c.y + 2, 50, 11), NSTextAlignmentLeft);
        }
        [NSGraphicsContext restoreGraphicsState];
    }
    NSString *sig = self.signature;
    if (!self.cache[@"ui"] || ![self.cache[@"uiSig"] isEqual:sig]) { self.cache[@"ui"] = offscreen(b.size, self.scale, ^{ [self drawStill]; }); self.cache[@"uiSig"] = sig; }
    [(NSImage *)self.cache[@"ui"] drawInRect:b fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
    {   /* Play: its brackets breathing */
        CGFloat d = 4 + 2 * sin(T * 2.2); brackets(NSInsetRect(self.playRect, -d, -d), [rgb(255, 96, 86) colorWithAlphaComponent:0.35 + 0.3 * (0.5 + 0.5 * sin(T * 2.2))]);
    }
    {   /* the teams' board: each team's light pulsing out of step, the mission clock running */
        NSRect sr = self.statusRect; NSArray<NSColor *> *tc = team_colors();
        for (NSInteger i = 0; i < 4; i++) {
            NSPoint c = NSMakePoint(NSMaxX(sr) - 84, sr.origin.y + 50 + i * 24); double a = 0.55 + 0.45 * (0.5 + 0.5 * sin(T * 2.4 + i * 1.3));
            draw_sprite([self sprite:[NSString stringWithFormat:@"led%ld", (long)i] colors:@[[tc[i] colorWithAlphaComponent:0.9], [tc[i] colorWithAlphaComponent:0.25], [NSColor colorWithWhite:0 alpha:0]]], c, 9, 9, a);
            fill(NSMakeRect(c.x - 2.5, c.y - 2.5, 5, 5), [tc[i] blendedColorWithFraction:0.35 ofColor:NSColor.whiteColor]);
        }
        int secs = (int)MAX(0.0, T); NSString *clock = [NSString stringWithFormat:@"%02d:%02d:%02d", secs / 3600, secs / 60 % 60, secs % 60];
        ktext(clock, F_DISP(15), [TEAL colorWithAlphaComponent:0.95], 1.5, NSMakeRect(NSMaxX(sr) - 96, sr.origin.y + 9, 84, 18), NSTextAlignmentRight);
    }
}
- (void)drawStill
{
    if (self.logo) {                                                   /* the game's own title (keyed out of the key art, else its main menu) */
        NSSize ls = self.logo.size; CGFloat lh = self.logoHD ? 150 : 140, lw = MIN(330, lh * ls.width / MAX(1, ls.height)); lh = lw * ls.height / MAX(1, ls.width);
        NSShadow *sh = [NSShadow new]; sh.shadowColor = [NSColor colorWithWhite:0 alpha:0.9]; sh.shadowBlurRadius = 8; sh.shadowOffset = NSMakeSize(0, -2);
        [NSGraphicsContext saveGraphicsState]; [sh set];
        [self.logo drawInRect:NSMakeRect(30, 18 + (150 - lh) / 2, lw, lh) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:@{NSImageHintInterpolation: @(NSImageInterpolationHigh)}];
        [NSGraphicsContext restoreGraphicsState];
    }
    else if (self.art) [self.art drawInRect:NSMakeRect(0, 0, 760, BANNER) fromRect:NSZeroRect operation:NSCompositingOperationCopy fraction:1 respectFlipped:YES
                                  hints:@{NSImageHintInterpolation: @(NSImageInterpolationHigh)}];
    else draw_text(@"RAINBOW SIX", F_TITLE, NSColor.whiteColor, NSMakeRect(0, 60, W, 50), NSTextAlignmentCenter);
    {   /* the credit and the game in a sentence, beside the title */
        CGFloat x0 = 380, x1 = self.statusRect.origin.x - 24;
        ktext(@"RED STORM ENTERTAINMENT  ·  1998", F_LBL(12), TEAL, 2.4, NSMakeRect(x0, 46, x1 - x0, 16), NSTextAlignmentLeft);
        fill(NSMakeRect(x0, 68, 46, 2), RED); fill(NSMakeRect(x0 + 50, 68.5, x1 - x0 - 50, 1), [TEAL_DIM colorWithAlphaComponent:0.7]);
        NSMutableParagraphStyle *ps = [NSMutableParagraphStyle new]; ps.lineSpacing = 2;
        NSShadow *bs = [NSShadow new]; bs.shadowColor = [NSColor colorWithWhite:0 alpha:0.85]; bs.shadowBlurRadius = 4;
        [@"John Clark's counter-terror unit plans every assault on the map to the second, then sends up to four teams through the door. One shot can end a mission."
            drawWithRect:NSMakeRect(x0, 80, x1 - x0, 100) options:NSStringDrawingUsesLineFragmentOrigin
            attributes:@{NSFontAttributeName: F_BODY(14.5), NSForegroundColorAttributeName: rgb(196, 218, 216), NSParagraphStyleAttributeName: ps, NSShadowAttributeName: bs}];
    }
    {   /* the teams' board (its lights and the clock are drawn live) */
        NSRect sr = self.statusRect; NSArray<NSColor *> *tc = team_colors(); NSArray *names = @[@"RED", @"GREEN", @"GOLD", @"BLUE"];
        [self plate:sr hot:NO];
        ktext(@"TEAM STATUS", F_LBL(11.5), TEAL, 2.4, NSMakeRect(sr.origin.x + 14, sr.origin.y + 9, 140, 18), NSTextAlignmentLeft);
        fill(NSMakeRect(sr.origin.x + 14, sr.origin.y + 31, sr.size.width - 28, 1), [TEAL_DIM colorWithAlphaComponent:0.7]);
        for (NSInteger i = 0; i < 4; i++) {
            CGFloat y = sr.origin.y + 38 + i * 24;
            fill(NSMakeRect(sr.origin.x + 14, y + 4, 4, 16), tc[i]);
            ktext(names[i], F_DISP(16), TEXT, 2, NSMakeRect(sr.origin.x + 26, y + 2, 80, 22), NSTextAlignmentLeft);
            ktext(@"TEAM", F_LBL(10), NOTE, 1.5, NSMakeRect(sr.origin.x + 86, y + 2, 50, 22), NSTextAlignmentLeft);
            ktext(@"READY", F_LBL(11), [tc[i] blendedColorWithFraction:0.25 ofColor:NSColor.whiteColor], 2, NSMakeRect(NSMaxX(sr) - 72, y + 2, 60, 22), NSTextAlignmentRight);
        }
        NSString *ed = have_spec ? [@"CO-OP " stringByAppendingString:version] : @"NATIVE";
        NSFont *ef = F_LBL(10.5); CGFloat ew = [ed sizeWithAttributes:@{NSFontAttributeName: ef, NSKernAttributeName: @1.5}].width + 14;
        NSRect er = NSMakeRect(sr.origin.x + 128, sr.origin.y + 9, ew, 17); fill(er, [RED colorWithAlphaComponent:0.85]);
        ktext(ed, ef, NSColor.whiteColor, 1.5, NSInsetRect(er, 0, 0), NSTextAlignmentCenter);
    }
    {                                                                  /* the portrait's frame: a teal sight, its window clear */
        NSRect pr = self.portraitRect, in = NSInsetRect(pr, 9, 9);
        NSShadow *ps = [NSShadow new]; ps.shadowColor = [NSColor colorWithWhite:0 alpha:0.85]; ps.shadowBlurRadius = 16; ps.shadowOffset = NSMakeSize(0, -5);
        [NSGraphicsContext saveGraphicsState]; [ps set]; fill(pr, rgb(8, 20, 24)); [NSGraphicsContext restoreGraphicsState];
        [[[NSGradient alloc] initWithStartingColor:rgb(18, 44, 48) endingColor:rgb(6, 14, 16)] drawInRect:pr angle:-70];
        [[TEAL_DIM colorWithAlphaComponent:0.9] setFill];
        for (CGFloat ty = pr.origin.y + 20; ty < NSMaxY(pr) - 16; ty += 10) { CGFloat len = fmod(ty - pr.origin.y, 40) < 10 ? 5 : 3;
            NSRectFill(NSMakeRect(pr.origin.x + 2, ty, len, 1)); NSRectFill(NSMakeRect(NSMaxX(pr) - 2 - len, ty, len, 1)); }
        NSRectFillUsingOperation(in, NSCompositingOperationClear);
        brackets(pr, TEAL); brackets(NSInsetRect(in, 6, 6), TEAL);
        if (0) { NSBezierPath *x = [NSBezierPath bezierPath]; x.lineWidth = 1;   /* (the sight is the live reticle now) */
        CGFloat cx = NSMidX(in), cy = NSMidY(in) - 30;
        [x appendBezierPathWithOvalInRect:NSMakeRect(cx - 9, cy - 9, 18, 18)];
        [x moveToPoint:NSMakePoint(cx - 22, cy)]; [x lineToPoint:NSMakePoint(cx - 12, cy)]; [x moveToPoint:NSMakePoint(cx + 12, cy)]; [x lineToPoint:NSMakePoint(cx + 22, cy)];
        [x moveToPoint:NSMakePoint(cx, cy - 22)]; [x lineToPoint:NSMakePoint(cx, cy - 12)]; [x moveToPoint:NSMakePoint(cx, cy + 12)]; [x lineToPoint:NSMakePoint(cx, cy + 22)]; [x stroke]; }
        ktext(@"TEAM RAINBOW", F_DISP(22), NSColor.whiteColor, 3, NSMakeRect(in.origin.x, NSMaxY(in) - 42, in.size.width, 26), NSTextAlignmentCenter);
        ktext(@"MULTINATIONAL  ·  COUNTER-TERROR", F_LBL(10.5), TEAL, 2, NSMakeRect(in.origin.x, NSMaxY(in) - 18, in.size.width, 14), NSTextAlignmentCenter);
    }
    fill(NSMakeRect(ROW_X, BANNER - 2, 46, 2), RED); fill(NSMakeRect(ROW_X + 50, BANNER - 1.5, ROW_W - 50, 1), [TEAL_DIM colorWithAlphaComponent:0.8]);
    ktext(self.open >= 0 ? @"" : @"MISSION SETUP", F_LBL(11), [TEAL colorWithAlphaComponent:0.9], 2.4, NSMakeRect(ROW_X, BANNER - 22, 200, 16), NSTextAlignmentLeft);
    ktext(@"NATIVE FOR APPLE SILICON  ·  METAL", F_LBL(10), [NOTE colorWithAlphaComponent:0.8], 2.2, NSMakeRect(NSMaxX(self.quitRect) + 20, H - 52, NSMinX(self.playRect) - NSMaxX(self.quitRect) - 40, 14), NSTextAlignmentCenter);
    ktext(self.open >= 0 ? @"↑↓ choose  ·  ←→ change  ·  Esc goes back" : @"↑↓ choose  ·  ←→ change  ·  Return opens  ·  Esc quits", F_BODY(11.5), [NOTE colorWithAlphaComponent:0.75], 0.3,
          NSMakeRect(NSMaxX(self.quitRect) + 20, H - 36, NSMinX(self.playRect) - NSMaxX(self.quitRect) - 40, 14), NSTextAlignmentCenter);
    if (self.open >= 0) {
        ktext(groups[self.open][@"title"], F_DISP(24), NSColor.whiteColor, 3, NSMakeRect(ROW_X, BANNER + 14, ROW_W, 30), NSTextAlignmentLeft);
        if (self.guide) [self drawGuide];
        else for (NSInteger k = 0; k < (NSInteger)self.items.count; k++) [self drawRow:k];
        NSString *cap = groups[self.open][@"caption"];
        if (cap.length && self.items.count) { NSRect last = [self rowRect:(NSInteger)self.items.count - 1];   /* a paragraph under the rows */
            [cap drawWithRect:NSMakeRect(last.origin.x, NSMaxY(last) + 16, last.size.width, 110) options:NSStringDrawingUsesLineFragmentOrigin
                   attributes:@{NSFontAttributeName: F_BODY(14), NSForegroundColorAttributeName: TEXT}]; }
    } else {
        for (NSInteger k = 0; k < (NSInteger)top_ids.count; k++) [self drawRow:k];
        for (NSInteger g = 0; g < (NSInteger)groups.count; g++) {
            NSRect r = [self groupRect:g]; BOOL hot = self.focus == (NSInteger)top_ids.count + g || self.hover == HIT_GROUP + g;
            [self plate:r hot:hot];
            NSMutableArray *sum = [NSMutableArray array];
            for (NSString *rid in visible_rows(groups[g][@"rows"])) { NSString *v, *n; row_label(rid, &v, &n); if (v.length && !row_secret(rid)) [sum addObject:v]; }
            BOOL guide = [groups[g][@"guide"] boolValue];
            NSString *big = guide ? (@{@"classic": @"Classic Keys", @"modern": @"Modern Keys", @"keyboard": @"Keyboard Only"}[layout_name()] ?: @"Custom Keys") : sum.firstObject ?: @"";
            NSString *small = guide ? @"Every action's keys; rebind any of them" : sum.count > 1 ? [[sum subarrayWithRange:NSMakeRange(1, sum.count - 1)] componentsJoinedByString:@"  ·  "] : @"";
            ktext([groups[g][@"title"] uppercaseString], F_LBL(11.5), hot ? TEAL : [TEAL colorWithAlphaComponent:0.85], 2.4, NSMakeRect(r.origin.x + 16, r.origin.y + 7, r.size.width - 60, 14), NSTextAlignmentLeft);
            NSInteger nrows = guide ? 0 : (NSInteger)visible_rows(groups[g][@"rows"]).count;
            for (NSInteger i = 0; i < MIN(nrows, (NSInteger)8); i++) fill(NSMakeRect(NSMaxX(r) - 16 - (MIN(nrows, 8) - i) * 6, r.origin.y + 10, 4, 4), i == 0 ? (hot ? RED : TEAL) : [TEAL_DIM colorWithAlphaComponent:0.6]);
            draw_text(big, F_DISP(19), hot ? NSColor.whiteColor : TEXT, NSMakeRect(r.origin.x + 16, r.origin.y + 22, r.size.width - 30, 22), NSTextAlignmentLeft);
            draw_text(small, F_BODY(12), NOTE, NSMakeRect(r.origin.x + 16, r.origin.y + 43, r.size.width - 30, 15), NSTextAlignmentLeft);
        }
        if (!have_spec) draw_text(@"No r6coop-launcher.json next to RainbowSix.exe: the game's own Options screen has its settings.", F_SMALL, NOTE,
                                  NSMakeRect(ROW_X, groups.count ? NSMaxY([self groupRect:(NSInteger)groups.count - 1]) + 14 : BANNER + 30, ROW_W, 18), NSTextAlignmentLeft);
    }
    [self drawButton:self.quitRect title:self.open >= 0 ? @"BACK" : @"QUIT" primary:NO hot:self.hover == HIT_QUIT];
    [self drawButton:self.playRect title:@"PLAY" primary:YES hot:self.hover == HIT_PLAY];
}
// ---- text rows: a field over the value, committed when it loses focus or on Return; Esc keeps the old text
- (void)editBegin:(NSInteger)k
{
    NSString *rid = self.items[k]; NSRect r = [self rowRect:k];
    NSTextField *e = row_secret(rid) ? [NSSecureTextField textFieldWithString:values[rid] ?: @""] : [NSTextField textFieldWithString:values[rid] ?: @""];
    e.frame = NSMakeRect(r.origin.x + 218, r.origin.y + floor((r.size.height - 24) / 2), r.size.width - 280, 24);
    e.bordered = NO; e.bezeled = NO; e.focusRingType = NSFocusRingTypeNone; e.drawsBackground = YES;
    e.backgroundColor = rgb(12, 34, 38); e.textColor = TEXT; e.font = arial(14.5, @"ArialMT"); e.delegate = self;
    [self addSubview:e]; self.edit = e; self.editRid = rid;
    [self.window makeFirstResponder:e]; [e selectText:nil];
    self.needsDisplay = YES;
}
- (void)editEnd:(BOOL)keep
{
    NSTextField *e = self.edit; NSString *rid = self.editRid; if (!e) return;
    self.edit = nil; self.editRid = nil;
    if (keep) { NSInteger max = [rows[rid][@"textmax"] integerValue] ?: 31; NSString *t = e.stringValue; if (row_secret(rid)) t = eg_trim(t);
                values[rid] = t.length > (NSUInteger)max ? [t substringToIndex:max] : t; refresh_top(); if (row_secret(rid)) save_secrets(); }
    [e removeFromSuperview]; [self.window makeFirstResponder:self]; self.needsDisplay = YES;
}
- (void)controlTextDidChange:(NSNotification *)n
{
    NSInteger max = [rows[self.editRid][@"textmax"] integerValue] ?: 31; NSTextField *e = self.edit;
    if (e && e.stringValue.length > (NSUInteger)max) e.stringValue = [e.stringValue substringToIndex:max];
}
- (BOOL)control:(NSControl *)c textView:(NSTextView *)tv doCommandBySelector:(SEL)sel
{
    if (sel == @selector(cancelOperation:)) { [self editEnd:NO]; return YES; }
    if (sel == @selector(insertNewline:) || sel == @selector(insertTab:)) { [self editEnd:YES]; return YES; }
    return NO;
}
- (void)controlTextDidEndEditing:(NSNotification *)n { if (self.edit) [self editEnd:YES]; }
// ---- input
- (void)updateTrackingAreas
{
    for (NSTrackingArea *t in self.trackingAreas) [self removeTrackingArea:t];
    [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:self.bounds options:NSTrackingMouseMoved | NSTrackingActiveAlways | NSTrackingInVisibleRect owner:self userInfo:nil]];
}
- (void)mouseMoved:(NSEvent *)e { NSInteger h = [self hit:[self convertPoint:e.locationInWindow fromView:nil]]; if (h != self.hover) { self.hover = h; self.needsDisplay = YES; } }
- (void)bindMouse:(NSString *)button { NSNumber *c = mouse[button]; if ([c isKindOfClass:NSNumber.class] && c.intValue > 0 && c.intValue < 256) [self doBind:c.intValue]; }
- (void)rightMouseDown:(NSEvent *)e { if (self.bind >= 0) [self bindMouse:@"right"]; else [super rightMouseDown:e]; }
- (void)otherMouseDown:(NSEvent *)e { if (self.bind >= 0 && e.buttonNumber == 2) [self bindMouse:@"middle"]; else if (self.bind < 0) [super otherMouseDown:e]; }
- (void)mouseDown:(NSEvent *)e
{
    NSPoint p = [self convertPoint:e.locationInWindow fromView:nil];
    if (self.bind >= 0) { [self bindMouse:@"left"]; return; }    /* while waiting for a key, a click is the left button */
    [self editEnd:YES];
    if (NSPointInRect(p, self.quitRect)) { [self back]; return; }
    if (NSPointInRect(p, self.playRect)) { [self play]; return; }
    if (self.guide) { NSInteger a = [self guideHit:p]; if (a >= 0) { self.bind = a; self.needsDisplay = YES; } return; }
    for (NSInteger k = 0; k < (NSInteger)self.items.count; k++) {
        NSRect r = [self rowRect:k]; if (!NSPointInRect(p, r)) continue;
        NSString *rid = self.items[k]; self.focus = k;
        if (![str(rows[rid][@"type"]) isEqualToString:@"text"] && p.x >= NSMaxX(r) - 47 && p.x < NSMaxX(r) - 27) cycle(rid, -1);   /* the "<" */
        else [self activate:k];
        self.needsDisplay = YES; return;
    }
    if (self.open < 0) for (NSInteger g = 0; g < (NSInteger)groups.count; g++) if (NSPointInRect(p, [self groupRect:g])) { [self activate:(NSInteger)top_ids.count + g]; return; }
}
- (void)scrollPage:(NSInteger)d { NSInteger s = MAX(0, MIN(self.pages - 1, self.scroll + d)); if (s != self.scroll) { self.scroll = s; self.needsDisplay = YES; } }
- (void)scrollWheel:(NSEvent *)e
{
    if (!self.guide) return;
    if (e.phase == NSEventPhaseBegan) self.wheel = 0;
    self.wheel += e.hasPreciseScrollingDeltas ? e.scrollingDeltaY : e.scrollingDeltaY * 40;   /* a page per notch, or per 40 points of a swipe */
    if (self.wheel <= -40) { self.wheel = 0; [self scrollPage:1]; }
    else if (self.wheel >= 40) { self.wheel = 0; [self scrollPage:-1]; }
}
- (void)flagsChanged:(NSEvent *)e   /* Shift, Control, Option and Caps Lock come only as this: bound when pressed */
{
    if (self.bind < 0) return;
    NSEventModifierFlags f = e.modifierFlags; uint16_t c = e.keyCode;
    BOOL down = c == 0x39 || ((c == 0x38 || c == 0x3c) && (f & NSEventModifierFlagShift)) || ((c == 0x3b || c == 0x3e) && (f & NSEventModifierFlagControl))
             || ((c == 0x3a || c == 0x3d) && (f & NSEventModifierFlagOption));
    NSNumber *code = down ? vk_to_code[@(ds_mac_vk(c))] : nil;
    if (code) [self doBind:code.intValue];
}
- (void)keyDown:(NSEvent *)e
{
    uint16_t c = e.keyCode;
    if (self.bind >= 0) {
        if (c == 0x35) { self.bind = -1; self.needsDisplay = YES; }        /* Esc: cancel */
        else if (c == 0x75) [self doBind:0];                                 /* forward delete (fn-Delete): clear; Delete itself is Backspace */
        else { NSNumber *code = vk_to_code[@(ds_mac_vk(c))]; if (code) [self doBind:code.intValue]; }
        return;
    }
    NSInteger n = self.open < 0 ? (NSInteger)(top_ids.count + groups.count) : (NSInteger)self.items.count; if (n < 1) n = 1;
    switch (c) {
    case 0x35: [self back]; return;
    case 0x7e: if (!self.guide) { self.focus = (self.focus + n - 1) % n; self.needsDisplay = YES; } return;
    case 0x7d: if (!self.guide) { self.focus = (self.focus + 1) % n; self.needsDisplay = YES; } return;
    case 0x7b: case 0x7c: if (!self.guide && self.focus < (NSInteger)self.items.count) { cycle(self.items[self.focus], c == 0x7c ? 1 : -1); self.needsDisplay = YES; } return;
    case 0x24: case 0x4c: if (!self.guide) [self activate:self.focus]; return;
    case 0x74: case 0x79: if (self.guide) [self scrollPage:c == 0x79 ? 1 : -1]; return;
    }
    [super keyDown:e];
}
- (void)doBind:(int)code   /* the key now does this action, whatever it did before; 0 clears the action's keys */
{
    if (self.bind < 0 || self.bind >= (NSInteger)actions.count) return;
    uint8_t aid = (uint8_t)[actions[self.bind][@"id"] intValue], *km = keys.mutableBytes;
    if (code) km[1 + code] = aid;
    else for (int k = 0; k < 256; k++) if (km[1 + k] == aid) km[1 + k] = 0;
    self.bind = -1; self.needsDisplay = YES;
}
- (void)activate:(NSInteger)k
{
    NSArray *it = self.items;
    if (k < (NSInteger)it.count && !self.guide) {
        if ([str(rows[it[k]][@"type"]) isEqualToString:@"text"]) [self editBegin:k];
        else if ([str(rows[it[k]][@"type"]) isEqualToString:@"action"]) { offer_stop_relay(); refresh_top(); if (self.focus >= (NSInteger)self.items.count) self.focus = MAX(0, (NSInteger)self.items.count - 1); }
        else { cycle(it[k], 1); refresh_top(); }
    } else if (self.open < 0 && k >= (NSInteger)top_ids.count && k < (NSInteger)(top_ids.count + groups.count)) {
        self.open = k - (NSInteger)top_ids.count; self.focus = 0; self.bind = -1; self.scroll = 0; self.hover = HIT_NONE;
    }
    self.needsDisplay = YES;
}
- (void)back
{
    [self editEnd:YES];
    if (self.open >= 0) { self.focus = (NSInteger)top_ids.count + self.open; self.open = -1; self.bind = -1; self.hover = HIT_NONE; self.needsDisplay = YES; }
    else if (self.onQuit) self.onQuit();
}
- (void)play { [self editEnd:YES]; if (self.onPlay) self.onPlay(); }
@end

// ---------------------------------------------------------------- the window
/* Play: every option into registry.txt (only the game's key's values the spec names are replaced or added), the whole
 * key map into sherman.kmp. NO (and why) if a file couldn't be written. */
/* the title out of GOG's key art (store-key.png, 1600 wide): the crosshair's red and the letters' white kept, the dark
 * picture behind them gone (alpha from how red or how white a pixel is), the operative's pistol at the top right cut */
static NSImage *key_title(NSImage *src)
{
    CGImageRef cg = [src CGImageForProposedRect:NULL context:nil hints:nil]; if (!cg || CGImageGetWidth(cg) < 800) return nil;
    CGFloat k = CGImageGetWidth(cg) / 1600.0;
    CGImageRef part = CGImageCreateWithImageInRect(cg, CGRectMake(round(320 * k), round(100 * k), round(865 * k), round(460 * k))); if (!part) return nil;
    size_t w = CGImageGetWidth(part), h = CGImageGetHeight(part);
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef ctx = CGBitmapContextCreate(NULL, w, h, 8, w * 4, cs, kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGContextDrawImage(ctx, CGRectMake(0, 0, w, h), part); CGImageRelease(part);
    uint8_t *px = CGBitmapContextGetData(ctx);
    for (size_t y = 0; y < h; y++) for (size_t x = 0; x < w; x++) {
        uint8_t *q = px + 4 * (y * w + x); int r = q[0], g = q[1], b = q[2];
        int mx = MAX(r, MAX(g, b)), mn = MIN(r, MIN(g, b)), white = mx - mn < 45 && g <= r + 8 ? mn : 0;   /* (white: neutral, not the glove's green) */
        int lg = MAX(r - MAX(g, b), white), a = MIN(255, MAX(0, (lg - 80) * 255 / 60));
        if (x > 650 * k && y < 140 * k) a = 0;                                      /* (the pistol, above the letters) */
        q[0] = (uint8_t)(r * a / 255); q[1] = (uint8_t)(g * a / 255); q[2] = (uint8_t)(b * a / 255); q[3] = (uint8_t)a;
    }
    CGImageRef out = CGBitmapContextCreateImage(ctx); CGContextRelease(ctx); CGColorSpaceRelease(cs);
    NSImage *img = [[NSImage alloc] initWithCGImage:out size:NSMakeSize(w, h)]; CGImageRelease(out); return img;
}
static NSString *const KEY_ART_URL = @"https://images.gog-statics.com/eeef55fbde07676b7c9570b0fad4ba38a9a41c17b9575d5b24c69d503c87affa.png";   /* GOG's key art */
/* the backdrop's GOG screenshots (tools/r6_art.py's SHOTS, in order: gog-shot-<n>.jpg), as uploaded (640x480, 711x533),
 * and how much of each, from the top, is the picture (below it, the game's panel) */
static const struct { const char *hash; double keep; } SHOTS[] = {
    {"ad48697f06dde92ae9460923c170c966cd74bbf6ffeae3eecd96953c48b5ae02", 0.75},  {"8a378c212673c8464eb5fea499d0831ea74ca53518980c2a9c8106ad4750d173", 1.0},
    {"19e0495560ca3aeb6e1df014c26023a834c6e5063c144f12e30a66d5c72132ab", 0.825}, {"4a6cc7d59a2b50989c58252fdf971b0bf8ddc3a2cf23ba8e3b0421ba5c2d2385", 0.825},
    {"c0dd87ab65d7ba3cfa32acabd2192f6cc48fd96f462175c450567e1bd517f4d9", 0.825}, {"241253fa6b0722cc8e28bd6b32380ad8fb5fe6ff38b8237d9817e7d370258cc1", 0.75}};
enum { SHOT_N = sizeof SHOTS / sizeof SHOTS[0] };
static BOOL save_all(NSString *data, NSString *kmpName, NSString **why)
{
    NSString *regPath = [data stringByAppendingPathComponent:@"registry.txt"]; NSError *err = nil;
    if (have_spec && row_order.count) {
        reg_load(regPath);                                   /* again: the file as it is now */
        for (NSString *rid in row_order) write_value(rows[rid], values[rid] ?: @"");
        apply_online_registry();                             /* Play Online: the game options relay play needs, or the player's back */
        save_secrets();                                      /* the passphrase and token: never in registry.txt */
        if (!reg_save(regPath, &err)) { *why = [NSString stringWithFormat:@"%@: %@", regPath, err.localizedDescription]; return NO; }
        if (layouts.count) {
            NSString *dir = [data stringByAppendingPathComponent:@"game"], *path = find_ci(dir, kmpName) ?: [dir stringByAppendingPathComponent:kmpName];
            [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
            if (![[keys subdataWithRange:NSMakeRange(0, KMP_N)] writeToFile:path options:NSDataWritingAtomic error:&err]) {   /* always all 257 bytes */
                *why = [NSString stringWithFormat:@"%@: %@", path, err.localizedDescription]; return NO;
            }
        }
    }
    return YES;
}

/* Shows the launch window (modal) unless DS_NO_LAUNCHER is set; returns 0 to quit. DS_LAUNCHER_SHOT=<png> renders it
 * to an image instead (development): DS_LAUNCHER_OPEN=<group title> with that group's panel open, DS_LAUNCHER_PICK=<
 * layout> that layout chosen, DS_LAUNCHER_SET="id=value;..." those values, DS_LAUNCHER_BIND=<n> action n waiting for a
 * key (DS_LAUNCHER_KEY=<Mac key code> then presses one), DS_LAUNCHER_ROWS=1 prints every row's choices; DS_LAUNCHER_APPLY=1 then writes the files as Play would (without starting the game).
 * DS_LAUNCHER_PLAY_WINDOW=1 opens the window, presses Play through it (the lobby's or Edgegap's relay sheet included),
 * prints the relay settings Play would start the game with, and exits. */
/* Cut, Copy, Paste and Select All in the launcher's text boxes (a server's address, a token): Cocoa gives a text field
 * those keys only through an Edit menu, and the app has none until the game sets its own */
static void launcher_edit_menu(NSString *app)
{
    NSMenu *bar = [NSMenu new];
    NSMenuItem *ai = [NSMenuItem new]; NSMenu *am = [NSMenu new]; ai.submenu = am; [bar addItem:ai];
    [am addItemWithTitle:[@"Quit " stringByAppendingString:app] action:@selector(terminate:) keyEquivalent:@"q"];
    NSMenuItem *ei = [NSMenuItem new]; NSMenu *em = [[NSMenu alloc] initWithTitle:@"Edit"]; ei.submenu = em; [bar addItem:ei];
    [em addItemWithTitle:@"Undo" action:@selector(undo:) keyEquivalent:@"z"];
    [em addItemWithTitle:@"Redo" action:@selector(redo:) keyEquivalent:@"Z"];
    [em addItem:NSMenuItem.separatorItem];
    [em addItemWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@"x"];
    [em addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
    [em addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
    [em addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];
    NSApp.mainMenu = bar;
}
int ds_launcher_run(const char *game_dir, const char *data_dir)
{
    NSString *game = @(game_dir), *data = getenv("DS_LAUNCHER_HOME") ? @(getenv("DS_LAUNCHER_HOME")) : @(data_dir);
    rows = [NSMutableDictionary dictionary]; values = [NSMutableDictionary dictionary]; layouts = [NSMutableDictionary dictionary];
    key_names = [NSMutableDictionary dictionary]; vk_to_code = [NSMutableDictionary dictionary];
    row_order = [NSMutableArray array]; top_ids = @[]; groups = @[]; actions = @[]; mouse = @{}; version = @""; kmp_file = @"sherman.kmp";
    @try { have_spec = load_spec(game); }
    @catch (NSException *x) { (void)x; have_spec = NO; [rows removeAllObjects]; [row_order removeAllObjects]; [layouts removeAllObjects]; top_ids = @[]; groups = @[]; actions = @[]; }   /* a malformed spec: as none */
    if (!have_spec) { [rows removeAllObjects]; [row_order removeAllObjects]; [layouts removeAllObjects]; [key_names removeAllObjects]; [vk_to_code removeAllObjects]; top_ids = @[]; groups = @[]; actions = @[]; }
    add_modes(); if (have_spec) { add_mac_rows(); add_online_rows(); }
    reg_load([data stringByAppendingPathComponent:@"registry.txt"]);
    for (NSString *rid in rows) values[rid] = read_value(rows[rid]);
    launcher_data = data;
    prepare_online();
    /* the key map now: the data folder's copy (the runtime reads it first), else the game folder's, else Classic */
    NSString *ovd = [data stringByAppendingPathComponent:@"game"];
    keys = read_kmp(find_ci(ovd, kmp_file)) ?: read_kmp(find_ci(game, kmp_file)) ?: [(layouts[@"classic"] ?: [NSMutableData dataWithLength:KMP_N]) mutableCopy];
    const char *shot = getenv("DS_LAUNCHER_SHOT");
    if (getenv("DS_NO_LAUNCHER") && !shot) { apply(); return 1; }   /* the stored settings, no window */
    if (getenv("DS_LAUNCHER_PLAY") && !shot) {             /* tests: Play pressed at once, through the real Play path */
        NSString *bad = online_check(), *why = nil;
        if (bad) { fprintf(stderr, "launcher: %s\n", bad.UTF8String); exit(1); }
        if (!save_all(data, kmp_file, &why)) { fprintf(stderr, "launcher: couldn't save the settings: %s\n", why.UTF8String); exit(1); }
        NSString *err = nil;
        if (!resolve_relay(nil, ^(NSString *t) { fprintf(stderr, "launcher: %s\n", t.UTF8String); }, NULL, &err)) { fprintf(stderr, "launcher: %s\n", err.UTF8String); exit(1); }
        relay_env(data); apply(); return 1;
    }

    DSLaunchView *v = [[DSLaunchView alloc] initWithFrame:NSMakeRect(0, 0, W, H)];
    v.open = -1; v.bind = -1; v.hover = HIT_NONE;
    v.art = read_rsb([game stringByAppendingPathComponent:@"data/bitmap/mm_bg.RSB"], 16, 186);   /* the menu's art without its top and bottom */
    if (!v.art) { NSString *b = find_ci([game stringByAppendingPathComponent:@"data/bitmap"], @"mm_bg.RSB"); if (b) v.art = read_rsb(b, 16, 186); }
    {   /* the title keyed out of the menu's picture (its brightness the opacity: it sits on black there); the slides; the portrait */
        NSString *mm = [game stringByAppendingPathComponent:@"data/bitmap/mm_bg.RSB"];
        if (![NSFileManager.defaultManager fileExistsAtPath:mm]) mm = find_ci([game stringByAppendingPathComponent:@"data/bitmap"], @"mm_bg.RSB");
        NSImage *menu = mm ? read_rsb(mm, 0, 0) : nil;
        CGImageRef cg = [menu CGImageForProposedRect:NULL context:nil hints:nil];
        if (cg) {
            size_t w = CGImageGetWidth(cg), h = CGImageGetHeight(cg), lw = w * 52 / 100; NSMutableData *px = [NSMutableData dataWithLength:w * h * 4];
            CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB(); CGContextRef c = CGBitmapContextCreate(px.mutableBytes, w, h, 8, w * 4, cs, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
            CGContextDrawImage(c, CGRectMake(0, 0, w, h), cg); CGContextRelease(c);
            uint8_t *d = px.mutableBytes; size_t y0 = h, y1 = 0;
            for (size_t y = 16; y < MIN(h, (size_t)186); y++) for (size_t x = 0; x < lw; x++) { uint8_t *q = d + (y * w + x) * 4; if (MAX(q[0], MAX(q[1], q[2])) > 90) { if (y < y0) y0 = y; if (y > y1) y1 = y; } }   /* (the title, at the menu's top left) */
            if (y1 > y0) {
                y0 = y0 > 4 ? y0 - 4 : 0; y1 = MIN(h - 1, y1 + 4); size_t oh = y1 - y0 + 1; NSMutableData *o = [NSMutableData dataWithLength:lw * oh * 4]; uint8_t *od = o.mutableBytes;
                for (size_t y = 0; y < oh; y++) for (size_t x = 0; x < lw; x++) {
                    const uint8_t *q = d + ((y0 + y) * w + x) * 4; double m = MAX(q[0], MAX(q[1], q[2])) / 255.0, a = m < 0.06 ? 0 : MIN(1.0, m * 1.5);
                    double edge = MIN((double)MIN(x, lw - 1 - x), 24.0) / 24.0; a *= edge;                  /* (feathered at the cut) */
                    uint8_t *r = od + (y * lw + x) * 4; r[0] = (uint8_t)MIN(q[0], a * 255); r[1] = (uint8_t)MIN(q[1], a * 255); r[2] = (uint8_t)MIN(q[2], a * 255); r[3] = (uint8_t)(a * 255);
                }
                CGDataProviderRef dp = CGDataProviderCreateWithCFData((__bridge CFDataRef)o);
                CGImageRef li = CGImageCreate(lw, oh, 8, 32, lw * 4, cs, (CGBitmapInfo)kCGImageAlphaPremultipliedLast, dp, NULL, false, kCGRenderingIntentDefault);
                if (li) { v.logo = [[NSImage alloc] initWithCGImage:li size:NSMakeSize(lw, oh)]; CGImageRelease(li); }
                CGDataProviderRelease(dp);
            }
            CGColorSpaceRelease(cs);
        }
        NSString *artHome = getenv("DS_LAUNCHER_ART") ? @(getenv("DS_LAUNCHER_ART")) : [data stringByAppendingPathComponent:@"art"];
        NSArray *dirs = getenv("DS_LAUNCHER_ART") ? @[artHome] : @[artHome, [NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:@"art"]];
        NSImage *(^pic)(NSString *) = ^NSImage *(NSString *name) {
            for (NSString *dd in dirs) { NSImage *i = [[NSImage alloc] initWithContentsOfFile:[dd stringByAppendingPathComponent:name]]; if (i.size.width > 16) return i; }
            return nil;
        };
        NSMutableArray *own = [NSMutableArray array];
        for (int k = 1; k <= 12; k++) { NSImage *i = pic([NSString stringWithFormat:@"intro-%d.jpg", k]); if (i) [own addObject:i]; }
        if (menu) [own insertObject:menu atIndex:MIN(own.count, (NSUInteger)2)];
        NSArray<NSImage *> *(^shots)(void) = ^NSArray<NSImage *> *(void) {   /* GOG's screenshots as uploaded (gog-shot-<n>.jpg), the game's panel cut off */
            NSMutableArray *got = [NSMutableArray array];
            for (int k = 0; k < SHOT_N; k++) {
                NSImage *i = pic([NSString stringWithFormat:@"gog-shot-%d.jpg", k + 1]); CGImageRef cg = [i CGImageForProposedRect:NULL context:nil hints:nil]; if (!cg) continue;
                CGImageRef top = CGImageCreateWithImageInRect(cg, CGRectMake(0, 0, CGImageGetWidth(cg), floor(CGImageGetHeight(cg) * SHOTS[k].keep))); if (!top) continue;
                [got addObject:[[NSImage alloc] initWithCGImage:top size:NSMakeSize(CGImageGetWidth(top), CGImageGetHeight(top))]]; CGImageRelease(top);
            }
            if (!got.count) for (int k = 1; k <= 6; k++) { NSImage *i = pic([NSString stringWithFormat:@"store-shot-%d.jpg", k]); if (i) [got addObject:i]; }   /* (an older install's) */
            return got;
        };
        NSArray *(^mix)(NSArray *) = ^NSArray *(NSArray *store) {
            NSMutableArray *sc = [NSMutableArray array];
            for (NSUInteger k = 0; k < MAX(own.count, store.count); k++) { if (k < own.count) [sc addObject:own[k]]; if (k < store.count) [sc addObject:store[k]]; }
            return sc;
        };
        v.scenes = mix(shots());
        {   /* shots not there yet (an older install): fetched once into the art folder, in the backdrop as they arrive */
            NSMutableArray<NSNumber *> *missing = [NSMutableArray array];
            for (int k = 0; k < SHOT_N; k++) if (!pic([NSString stringWithFormat:@"gog-shot-%d.jpg", k + 1])) [missing addObject:@(k)];
            if (missing.count && !getenv("DS_LAUNCHER_OFFLINE") && !getenv("DS_NO_DOWNLOADS")) {
                dispatch_group_t all = dispatch_group_create(); __weak DSLaunchView *wv = v;
                for (NSNumber *k in missing) {
                    dispatch_group_enter(all);
                    NSURL *u = [NSURL URLWithString:[NSString stringWithFormat:@"https://images.gog-statics.com/%s.jpg", SHOTS[k.intValue].hash]];
                    [[NSURLSession.sharedSession dataTaskWithURL:u completionHandler:^(NSData *d, NSURLResponse *r, NSError *err) {
                        if (!err && [(NSHTTPURLResponse *)r statusCode] == 200 && d.length > 15000 && [NSBitmapImageRep imageRepWithData:d].pixelsWide >= 600) {
                            [NSFileManager.defaultManager createDirectoryAtPath:artHome withIntermediateDirectories:YES attributes:nil error:nil];
                            [d writeToFile:[artHome stringByAppendingPathComponent:[NSString stringWithFormat:@"gog-shot-%d.jpg", k.intValue + 1]] atomically:YES];
                        }
                        dispatch_group_leave(all);
                    }] resume];
                }
                if (shot) { dispatch_group_wait(all, dispatch_time(DISPATCH_TIME_NOW, 25 * NSEC_PER_SEC)); v.scenes = mix(shots()); }
                else dispatch_group_notify(all, dispatch_get_main_queue(), ^{ DSLaunchView *sv = wv; if (sv) sv.scenes = mix(shots()); });
            }
        }
        NSImage *box = pic(@"store-portrait.jpg");
        if (box) { v.portrait = box; v.portraitFx = 0.55; v.portraitFy = 1.0; v.portraitZ = 1.48; }   /* the box's operative (its title cut off above) */
        else { v.portrait = menu ?: v.art; v.portraitFx = 0.92; v.portraitFy = 0.4; v.portraitZ = 1.0; }   /* the menu's operative in his balaclava */
        __weak DSLaunchView *wv = v;
        void (^useKey)(NSImage *) = ^(NSImage *key) {   /* GOG's key art: the operative in his goggles (sharp at the portrait's size) and the title */
            DSLaunchView *sv = wv; if (!sv || key.size.width < 800) return;
            sv.portrait = key; sv.portraitFx = 0.895; sv.portraitFy = 0.5; sv.portraitZ = 1.0;   /* (the muzzle, his face and the whole SIX: 527 of the key art's pixels across, its own shape kept) */
            NSImage *t = key_title(key); if (t) { sv.logo = t; sv.logoHD = YES; }
            [sv.cache removeObjectForKey:@"uiSig"]; sv.needsDisplay = YES;
        };
        NSImage *key = pic(@"store-key.png");
        if (key) useKey(key);
        else if (!getenv("DS_LAUNCHER_OFFLINE") && !getenv("DS_NO_DOWNLOADS")) {   /* not there yet (an older install): fetched once into the art folder */
            dispatch_semaphore_t done = shot ? dispatch_semaphore_create(0) : nil;
            [[NSURLSession.sharedSession dataTaskWithURL:[NSURL URLWithString:KEY_ART_URL] completionHandler:^(NSData *d, NSURLResponse *r, NSError *err) {
                NSImage *got = !err && [(NSHTTPURLResponse *)r statusCode] == 200 && d.length > 100000 ? [[NSImage alloc] initWithData:d] : nil;
                if (got) {
                    [NSFileManager.defaultManager createDirectoryAtPath:artHome withIntermediateDirectories:YES attributes:nil error:nil];
                    [d writeToFile:[artHome stringByAppendingPathComponent:@"store-key.png"] atomically:YES];
                    if (!done) dispatch_async(dispatch_get_main_queue(), ^{ useKey(got); }); else useKey(got);
                }
                if (done) dispatch_semaphore_signal(done);
            }] resume];
            if (done) dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 25 * NSEC_PER_SEC));
        }
    }
    if (shot) {   /* development: the window as an image */
        const char *e;
        if ((e = getenv("DS_LAUNCHER_PICK")) && layouts[@(e)]) [keys setData:layouts[@(e)]];
        if ((e = getenv("DS_LAUNCHER_SET")))
            for (NSString *kv in [@(e) componentsSeparatedByString:@";"]) { NSRange eq = [kv rangeOfString:@"="]; NSString *id_ = eq.location != NSNotFound ? [kv substringToIndex:eq.location] : nil;
                if (id_ && rows[id_]) values[id_] = [kv substringFromIndex:eq.location + 1]; }
        refresh_top();
        if ((e = getenv("DS_LAUNCHER_OPEN"))) for (NSInteger i = 0; i < (NSInteger)groups.count; i++) if ([groups[i][@"title"] caseInsensitiveCompare:@(e)] == NSOrderedSame) v.open = i;
        if ((e = getenv("DS_LAUNCHER_BIND")) && v.guide && atoi(e) < (NSInteger)actions.count) v.bind = atoi(e);
        if ((e = getenv("DS_LAUNCHER_SCROLL"))) [v scrollPage:atoi(e)];
        if (getenv("DS_LAUNCHER_ROWS")) for (NSString *rid in row_order) {   /* each row's choices, as the window has them */
            NSMutableArray *l = [NSMutableArray array]; for (NSDictionary *c in choices(rid)) [l addObject:str(dict(c)[@"value"]) ?: @"?"];
            printf("row %s = %s: %s\n", rid.UTF8String, values[rid].UTF8String, [l componentsJoinedByString:@" "].UTF8String);
        }
        if ((e = getenv("DS_LAUNCHER_KEY")) && v.bind >= 0)        /* that Mac key code pressed, as the window would get it */
            [v keyDown:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0 timestamp:0 windowNumber:0 context:nil
                                      characters:@"" charactersIgnoringModifiers:@"" isARepeat:NO keyCode:(unsigned short)strtol(e, NULL, 0)]];
        v.t = getenv("DS_LAUNCHER_TIME") ? atof(getenv("DS_LAUNCHER_TIME")) : 4.0;
        NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:(NSInteger)v.bounds.size.width * 2 pixelsHigh:(NSInteger)v.bounds.size.height * 2
                                                                    bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSCalibratedRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
        rep.size = v.bounds.size;
        [v displayRectIgnoringOpacity:v.bounds inContext:[NSGraphicsContext graphicsContextWithBitmapImageRep:rep]];
        if (getenv("DS_LAUNCHER_TIMING")) {
            double t0 = CACurrentMediaTime();
            for (int k = 0; k < 60; k++) { v.t += 1.0 / 60; [v displayRectIgnoringOpacity:v.bounds inContext:[NSGraphicsContext graphicsContextWithBitmapImageRep:rep]]; }
            fprintf(stderr, "frame: %.1f ms\n", (CACurrentMediaTime() - t0) * 1000 / 60);
        }
        [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:@(shot) atomically:YES];
        if (getenv("DS_LAUNCHER_APPLY")) {          /* development: the files written as Play would */
            NSString *bad = online_check(); if (bad) printf("launcher: %s\n", bad.UTF8String);
            NSString *why = nil; BOOL ok = !bad && save_all(data, kmp_file, &why);
            if (ok && !resolve_relay(nil, ^(NSString *t) { printf("launcher: %s\n", t.UTF8String); }, NULL, &why)) { ok = NO; printf("launcher: %s\n", why.UTF8String); }
            if (ok) relay_env(data);
            for (NSString *n in @[@"R6_RELAY", @"R6_ROOM", @"R6_RELAY_CODE", @"R6_RELAY_NAME", @"R6_RELAY_BUILD", @"R6_RELAY_STATUS", @"R6_RELAY_LOCAL_PORT"])
                printf("launcher: %s=%s\n", n.UTF8String, getenv(n.UTF8String) ?: "(unset)");
            apply(); const char *f = getenv("DSR_FPSCAP"), *vs = getenv("DSR_VSYNC"), *wm = getenv("DS_WINDOW_MODE");
            printf("launcher: %s (controls %s; DSR_FPSCAP=%s DSR_VSYNC=%s DS_WINDOW_MODE=%s)\n", ok ? "saved" : why.UTF8String, layout_name().UTF8String,
                   f ? f : "(unset)", vs ? vs : "(unset)", wm ? wm : "(unset)");
        }
        return 0;
    }

    launcher_edit_menu(@"Rainbow Six");
    NSWindow *w = [[NSWindow alloc] initWithContentRect:v.frame styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskFullSizeContentView
                                                backing:NSBackingStoreBuffered defer:NO];
    w.releasedWhenClosed = NO;   /* ARC owns it: AppKit's default would release it again when the close button closes it (a crash on exit) */
    w.titlebarAppearsTransparent = YES; w.titleVisibility = NSWindowTitleHidden; w.movableByWindowBackground = NO; w.title = @"Rainbow Six co-op";
    w.backgroundColor = BG; w.contentView = v; [w center]; [w makeFirstResponder:v];
    __block int result = 0; __weak NSWindow *ww = w;
    { extern void (*ds_before_exit)(void); ds_before_exit = offer_stop_relay; }   /* main.m: when the game ends */
    v.onPlay = ^{
        NSString *why = nil, *bad = online_check();
        if (bad) {                                    /* Play Online's settings first: nothing is saved or started */
            NSAlert *a = [NSAlert new]; a.messageText = @"Play Online"; a.informativeText = bad; [a runModal];
            return;
        }
        if (!save_all(data, kmp_file, &why)) {        /* the window stays: nothing is started with half the settings */
            NSAlert *a = [NSAlert new]; a.messageText = @"Couldn't save the settings"; a.informativeText = why ?: @""; [a runModal];
            return;
        }
        NSString *from = values[@"relay_from"] ?: @"fly", *mode = values[@"online_mode"] ?: @"off";
        BOOL fetch = ![mode isEqualToString:@"off"] && ([from isEqualToString:@"lobby"] || ([from isEqualToString:@"account"] && [mode isEqualToString:@"host"]));
        if (!fetch) { relay_resolved = code_resolved = nil; result = 1; [NSApp stopModal]; return; }
        /* the lobby or Edgegap gets the relay ready: a sheet with what is happening and Cancel */
        NSPanel *sheet = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 420, 128) styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
        NSTextField *label = [NSTextField labelWithString:@"Getting a relay ready"]; label.frame = NSMakeRect(64, 76, 340, 34); label.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
        NSTextField *sub = [NSTextField labelWithString:@"It can take a minute."]; sub.frame = NSMakeRect(64, 56, 340, 20); sub.textColor = NSColor.secondaryLabelColor;
        NSProgressIndicator *spin = [[NSProgressIndicator alloc] initWithFrame:NSMakeRect(22, 82, 28, 28)]; spin.style = NSProgressIndicatorStyleSpinning; [spin startAnimation:nil];
        NSButton *cancel = [NSButton buttonWithTitle:@"Cancel" target:nil action:nil]; cancel.frame = NSMakeRect(310, 12, 96, 32); cancel.keyEquivalent = @"\033";
        for (NSView *x in @[label, sub, spin, cancel]) [sheet.contentView addSubview:x];
        __block BOOL stopped = NO; __block NSString *started = nil; NSWindow *w = ww;
        EGBlockTarget *tgt = [[EGBlockTarget alloc] initWithBlock:^{ stopped = YES; [ww endSheet:sheet]; }];
        cancel.target = tgt; cancel.action = @selector(fire);
        objc_setAssociatedObject(cancel, "eg_target", tgt, OBJC_ASSOCIATION_RETAIN);
        [w beginSheet:sheet completionHandler:nil];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSString *err = nil, *rid = nil;
            BOOL ok = resolve_relay(^BOOL { return stopped; }, ^(NSString *t) { dispatch_async(dispatch_get_main_queue(), ^{ label.stringValue = t; }); }, &rid, &err);
            started = rid;
            dispatch_async(dispatch_get_main_queue(), ^{
                if (stopped) {                        /* cancelled: a relay asked for on the player's account was never used */
                    if (started && ![relay_running[@"request_id"] isEqual:started]) { NSString *tok = eg_trim(values[@"eg_token"]), *r = started;
                        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ NSString *e2 = nil; eg_stop(tok, r, &e2); }); }
                    else if (started) { NSString *tok = eg_trim(values[@"eg_token"]), *r = started; save_running(nil);
                        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ NSString *e2 = nil; eg_stop(tok, r, &e2); }); }
                    relay_resolved = code_resolved = nil; return;
                }
                [ww endSheet:sheet];
                if (!ok) { NSAlert *a = [NSAlert new]; a.messageText = @"Play Online"; a.informativeText = err ?: @"Couldn't get a relay."; [a runModal]; return; }
                if ([from isEqualToString:@"account"] && !getenv("DS_LAUNCHER_PLAY_WINDOW")) {   /* friends without the lobby need the relay and the room code */
                    NSString *invite = [NSString stringWithFormat:@"Relay %@, room %@", relay_resolved, pretty(canon(values[@"host_code"]))];
                    NSAlert *a = [NSAlert new]; a.messageText = @"Your relay is ready";
                    a.informativeText = [NSString stringWithFormat:@"%@%@. Friends set Relay From to Edgegap, type the relay under Relay, and join room %@.",
                                         relay_resolved, [relay_running[@"location"] length] ? [NSString stringWithFormat:@" (%@)", relay_running[@"location"]] : @"",
                                         pretty(canon(values[@"host_code"]))];
                    [a addButtonWithTitle:@"Copy and Play"]; [a addButtonWithTitle:@"Play"];
                    if ([a runModal] == NSAlertFirstButtonReturn) { [NSPasteboard.generalPasteboard clearContents]; [NSPasteboard.generalPasteboard setString:invite forType:NSPasteboardTypeString]; }
                }
                result = 1; [NSApp stopModal];
            });
        });
    };
    v.onQuit = ^{ result = 0; [NSApp stopModal]; };
    [[NSNotificationCenter defaultCenter] addObserverForName:NSWindowWillCloseNotification object:w queue:nil usingBlock:^(NSNotification *n) { (void)n; [NSApp stopModal]; }];
    [NSApp activateIgnoringOtherApps:YES];
    [w makeKeyAndOrderFront:nil];
    /* the animation, 60 times a second, in the modal loop's mode too */
    double t0 = CACurrentMediaTime(); __weak DSLaunchView *wv = v;
    NSTimer *anim = [NSTimer timerWithTimeInterval:1.0 / 60 repeats:YES block:^(NSTimer *tm) {
        DSLaunchView *sv = wv; if (!sv) return;
        double t = sv.t = CACurrentMediaTime() - t0; sv.needsDisplay = YES;
        static double lastT; if (getenv("DS_LAUNCHER_TIMING") && t - lastT >= 1) { fprintf(stderr, "fps: %.0f\n", frames_drawn / (t - lastT)); frames_drawn = 0; lastT = t; if (t > 6) [NSApp stopModal]; }
    }];
    [[NSRunLoop currentRunLoop] addTimer:anim forMode:NSRunLoopCommonModes];
    if (getenv("DS_LAUNCHER_PLAY_WINDOW"))                     /* tests: Play pressed through this window (the relay sheet included) */
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{ if (v.onPlay) v.onPlay(); });
    [NSApp runModalForWindow:w];
    [anim invalidate];
    [w orderOut:nil];
    if (!result) { offer_stop_relay(); return 0; }
    if (getenv("DS_LAUNCHER_PLAY_WINDOW")) {                   /* ... and what Play would start the game with, without starting it */
        relay_env(data);
        for (NSString *n in @[@"R6_RELAY", @"R6_ROOM", @"R6_RELAY_CODE"]) printf("launcher: %s=%s\n", n.UTF8String, getenv(n.UTF8String) ?: "(unset)");
        exit(0);
    }
    relay_env(data); apply();
    return 1;
}
