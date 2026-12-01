/* The crash log: the launcher's option and its wording (crash_log.m does the rest). On unless the player turns it off.
 * The launcher keeps the choice in <data>/launcher.plist as "crashLog" = "on" / "off"; CRASH_LOG=0/1 in the environment
 * (a suite's launcher starting a game) overrides it. */
#ifndef CRASH_LOG_H
#define CRASH_LOG_H
#import <Foundation/Foundation.h>

#define CRASHLOG_KEY @"crashLog"
#define CRASHLOG_TOGGLE @"Keep a crash log"
#define CRASHLOG_CAPTION @"If the game stops unexpectedly, a short log is saved and shown to you, with a button to send it as a report. " \
    "It holds the game and its version, the error and where it stopped, your macOS version and Mac model. Nothing personal is " \
    "collected: no name, no files, no game media. Nothing is sent unless you press Send report."

/* The launcher's row: two choices, the first (on) the default. */
static inline NSArray<NSDictionary *> *crashlog_choices(void)
{
    return @[@{@"value": @"on", @"label": CRASHLOG_TOGGLE, @"note": @"Nothing personal; sent only if you press Send report"},
             @{@"value": @"off", @"label": @"Off", @"note": @"No log is kept or shown"}];
}
static inline BOOL crashlog_pref_on(NSDictionary *saved)
{
    const char *e = getenv("CRASH_LOG");
    if (e && *e) return atoi(e) != 0;
    id v = saved[CRASHLOG_KEY];
    if ([v isKindOfClass:NSNumber.class]) return [v boolValue];
    return ![v isKindOfClass:NSString.class] || ![v isEqualToString:@"off"];
}
#endif
