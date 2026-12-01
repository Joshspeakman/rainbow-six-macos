/* edgegap_client.m: Edgegap and the lobby from a macOS launcher (Foundation only). #include it once in the launcher's
 * source; everything here is static. The calls block: run them off the main thread.
 *
 * As edgegap.py (edgegap-kit): deploy near the players' public addresses (POST /v2/deployments), follow it
 * (GET /v1/status/<id>) until ready, read its address (the named port's external port: Edgegap picks it), stop it
 * (DELETE /v1/stop/<id>); and the lobby's client (POST/GET/PUT/DELETE /v1/sessions/<game>, the passphrase as a
 * Bearer). The API token goes only to the Edgegap API, in "Authorization: token ..."; it is never logged or put in
 * an error. EDGEGAP_API_URL names another API base (tests).
 *
 * Errors come back as a sentence for the player in *err (nil on success). The secrets (lobby passphrase, Edgegap
 * token) are kept by eg_secrets_* in a file readable by the player alone, never in the game's own settings. */
#import <Foundation/Foundation.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

static NSString *eg_api_base(void)
{
    const char *e = getenv("EDGEGAP_API_URL");
    NSString *b = e && *e ? @(e) : @"https://api.edgegap.com";
    while ([b hasSuffix:@"/"]) b = [b substringToIndex:b.length - 1];
    return b;
}
static NSString *eg_trim(NSString *s) { return [s ?: @"" stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]; }
static NSString *eg_auth(NSString *token)            /* "token <it>": the dashboard's copy may carry the word already */
{
    NSString *t = eg_trim(token);
    return [t.lowercaseString hasPrefix:@"token "] ? t : [@"token " stringByAppendingString:t];
}

/* One request; returns the HTTP status (0 = no answer, *err says why) and the parsed JSON (or a string) in *body. */
static NSInteger eg_http(NSString *method, NSString *url, NSDictionary *headers, id json, NSTimeInterval timeout, id *body, NSString **err)
{
    *body = nil; if (err) *err = nil;
    NSURL *u = [NSURL URLWithString:url];
    if (!u) { if (err) *err = @"That isn't a web address."; return 0; }
    NSMutableURLRequest *rq = [NSMutableURLRequest requestWithURL:u cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:timeout];
    rq.HTTPMethod = method;
    [rq setValue:@"edgegap-kit/1" forHTTPHeaderField:@"User-Agent"];
    [rq setValue:@"application/json" forHTTPHeaderField:@"Accept"];
    for (NSString *k in headers) [rq setValue:headers[k] forHTTPHeaderField:k];
    if (json) { rq.HTTPBody = [NSJSONSerialization dataWithJSONObject:json options:0 error:nil]; [rq setValue:@"application/json" forHTTPHeaderField:@"Content-Type"]; }
    __block NSData *data = nil; __block NSInteger status = 0; __block NSError *nerr = nil;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    NSURLSessionConfiguration *cfg = NSURLSessionConfiguration.ephemeralSessionConfiguration;
    cfg.timeoutIntervalForRequest = timeout; cfg.timeoutIntervalForResource = timeout + 5;
    NSURLSession *s = [NSURLSession sessionWithConfiguration:cfg];
    [[s dataTaskWithRequest:rq completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
        data = d; nerr = e; status = [r isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)r).statusCode : 0;
        dispatch_semaphore_signal(done);
    }] resume];
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    [s finishTasksAndInvalidate];
    if (nerr || !status) {
        if (err) *err = [NSString stringWithFormat:@"Couldn't reach %@: %@", u.host ?: url, nerr.localizedDescription ?: @"no answer"];
        return 0;
    }
    id parsed = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : @{};
    *body = parsed ?: [[NSString alloc] initWithData:data ?: [NSData data] encoding:NSUTF8StringEncoding];
    return status;
}
static NSString *eg_message(id body, NSString *fallback)
{
    if ([body isKindOfClass:NSDictionary.class])
        for (NSString *k in @[@"message", @"error", @"detail", @"error_detail"]) { id v = body[k]; if ([v isKindOfClass:NSString.class] && eg_trim(v).length) return eg_trim(v); }
    if ([body isKindOfClass:NSString.class] && eg_trim(body).length && [body length] < 300 && ![body containsString:@"<"]) return eg_trim(body);
    return fallback;
}
static NSInteger eg_api(NSString *method, NSString *path, NSString *token, id json, id *body, NSString **err)
{
    if (!eg_trim(token).length) { *body = nil; if (err) *err = @"No Edgegap API token. Make one in Edgegap's dashboard: User Settings, Tokens."; return 0; }
    NSInteger st = eg_http(method, [eg_api_base() stringByAppendingString:path], @{@"Authorization": eg_auth(token)}, json, 20, body, err);
    if (st == 401 && err) *err = @"Edgegap refused the API token (401). Check it in User Settings, Tokens.";
    if (st == 403 && err) *err = @"Edgegap says that token may not do this (403).";
    if (st == 429 && err) *err = @"Edgegap asks to slow down (429). Try again in a moment.";
    return st;
}
static NSString *eg_q(NSString *s) { return [s stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLPathAllowedCharacterSet] ?: @""; }

/* This machine's public address (as the internet sees it), or nil. */
static NSString *eg_public_ip(NSString **err)
{
    const char *fixed = getenv("EDGEGAP_PUBLIC_IP");                  /* tests: no outside call */
    if (fixed && *fixed) return @(fixed);
    for (NSString *u in @[@"https://checkip.amazonaws.com/", @"https://api.ipify.org/"]) {
        id body; NSString *e = nil;
        NSInteger st = eg_http(@"GET", u, @{@"Accept": @"text/plain"}, nil, 8, &body, &e);
        NSString *t = [body isKindOfClass:NSString.class] ? eg_trim(body) : nil;
        if (st == 200 && t.length >= 7 && t.length <= 45 && [t rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdefABCDEF.:"].invertedSet].location == NSNotFound) return t;
    }
    if (err) *err = @"Couldn't find this computer's public address.";
    return nil;
}

/* A deployment of app/version placed by the players' public addresses: its request id, or nil. */
static NSString *eg_deploy(NSString *token, NSString *app, NSString *version, NSArray<NSString *> *ips, NSArray<NSString *> *tags, NSString **err)
{
    NSMutableArray *users = [NSMutableArray array];
    for (NSString *ip in ips) if (ip.length) [users addObject:@{@"user_type": @"ip_address", @"user_data": @{@"ip_address": ip}}];
    if (!users.count) { if (err) *err = @"A deployment needs at least one player's public address."; return nil; }
    NSMutableDictionary *b = [@{@"application": app, @"version": version, @"users": users} mutableCopy];
    if (tags.count) b[@"tags"] = tags;
    id body; NSInteger st = eg_api(@"POST", @"/v2/deployments", token, b, &body, err);
    if ((st == 200 || st == 201 || st == 202) && [body isKindOfClass:NSDictionary.class] && [body[@"request_id"] isKindOfClass:NSString.class]) return body[@"request_id"];
    if (!st || st == 401 || st == 403 || st == 429) return nil;
    if (err) *err = st == 422 ? @"Edgegap had no server free near you right now (422). Try again in a minute."
                 : [NSString stringWithFormat:@"Edgegap didn't start the server: %@.", eg_message(body, [NSString stringWithFormat:@"HTTP %ld", (long)st])];
    return nil;
}
/* Edgegap's description of a deployment; {"gone": YES} once it is no more; nil and *err on a failed call. */
static NSDictionary *eg_status(NSString *token, NSString *rid, NSString **err)
{
    id body; NSInteger st = eg_api(@"GET", [@"/v1/status/" stringByAppendingString:eg_q(eg_trim(rid))], token, nil, &body, err);
    if (st == 200 && [body isKindOfClass:NSDictionary.class]) return body;
    if (st == 404 || st == 410) return @{@"gone": @YES, @"request_id": rid ?: @""};
    if (st && err && !*err) *err = [NSString stringWithFormat:@"Edgegap didn't say how the server is: %@.", eg_message(body, [NSString stringWithFormat:@"HTTP %ld", (long)st])];
    return nil;
}
static NSString *eg_state(NSDictionary *st)          /* ready, deploying, error or gone */
{
    if ([st[@"gone"] boolValue]) return @"gone";
    NSString *cur = [st[@"current_status"] isKindOfClass:NSString.class] ? [st[@"current_status"] uppercaseString] : @"";
    if ([st[@"error"] boolValue] || [cur containsString:@"ERROR"]) return @"error";
    for (NSString *w in @[@"TERMINAT", @"STOPPED", @"STOPPING", @"DELETED"]) if ([cur containsString:w]) return @"gone";
    if ([st[@"running"] boolValue] || [cur hasSuffix:@"READY"]) return @"ready";
    return @"deploying";
}
static NSString *eg_location(NSDictionary *st)
{
    NSDictionary *l = [st[@"location"] isKindOfClass:NSDictionary.class] ? st[@"location"] : nil; NSMutableArray *p = [NSMutableArray array];
    for (NSString *k in @[@"city", @"country"]) if ([l[k] isKindOfClass:NSString.class] && [l[k] length]) [p addObject:l[k]];
    return [p componentsJoinedByString:@", "];
}
/* {"host", "port" (NSNumber), "address" ("host:port"), "location"} of a ready deployment: the named port, else the only one */
static NSDictionary *eg_endpoint(NSDictionary *st, NSString *portName, NSString **err)
{
    NSDictionary *ports = [st[@"ports"] isKindOfClass:NSDictionary.class] ? st[@"ports"] : nil, *p = nil;
    for (NSString *k in ports) if (portName && ([k caseInsensitiveCompare:portName] == NSOrderedSame || [[ports[k] valueForKey:@"name"] isEqual:portName])) p = ports[k];
    if (!p && ports.count == 1) p = ports.allValues.firstObject;
    NSString *host = [st[@"fqdn"] isKindOfClass:NSString.class] && [st[@"fqdn"] length] ? st[@"fqdn"] : st[@"public_ip"];
    NSInteger port = [p isKindOfClass:NSDictionary.class] ? [p[@"external"] integerValue] : 0;
    if (![host isKindOfClass:NSString.class] || !host.length || port <= 0) { if (err) *err = @"The server is ready but Edgegap gives no address for it."; return nil; }
    return @{@"host": host, @"port": @(port), @"address": [NSString stringWithFormat:@"%@:%ld", host, (long)port], @"location": eg_location(st)};
}
static BOOL eg_stop(NSString *token, NSString *rid, NSString **err)
{
    id body; NSInteger st = eg_api(@"DELETE", [@"/v1/stop/" stringByAppendingString:eg_q(eg_trim(rid))], token, nil, &body, err);
    if (st == 200 || st == 202 || st == 404 || st == 410) { if (err) *err = nil; return YES; }
    if (st && err && !*err) *err = [NSString stringWithFormat:@"Edgegap didn't stop the server: %@.", eg_message(body, [NSString stringWithFormat:@"HTTP %ld", (long)st])];
    return NO;
}
/* Until ready (its status) or failed (nil, *err); progress(sentence) on each change; cancelled() stops the wait. */
static NSDictionary *eg_wait_ready(NSString *token, NSString *rid, NSTimeInterval timeout, BOOL (^cancelled)(void), NSString **err)
{
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:timeout];
    for (;;) {
        if (cancelled && cancelled()) { if (err) *err = @"Cancelled."; return nil; }
        NSDictionary *st = eg_status(token, rid, err); if (!st) return nil;
        NSString *s = eg_state(st);
        if ([s isEqualToString:@"ready"]) return st;
        if ([s isEqualToString:@"error"]) { if (err) *err = [NSString stringWithFormat:@"The server failed to start: %@.", [st[@"error_detail"] isKindOfClass:NSString.class] && [st[@"error_detail"] length] ? st[@"error_detail"] : @"no reason given"]; return nil; }
        if ([s isEqualToString:@"gone"]) { if (err) *err = @"The server stopped before it was ready."; return nil; }
        if (end.timeIntervalSinceNow < 0) { if (err) *err = [NSString stringWithFormat:@"The server wasn't ready after %d seconds (request %@).", (int)timeout, rid]; return nil; }
        for (int k = 0; k < 30 && !(cancelled && cancelled()); k++) usleep(100000);    /* 3 s, a cancel heard within 0.1 s */
    }
}

/* ---- the lobby (edgegap-kit's lobby/lobby.py, or anything speaking its API) ---- */
static NSString *eg_lobby_base(NSString *url, NSString **err)
{
    NSString *u = eg_trim(url);
    if (!u.length) { if (err) *err = @"Type the lobby's address."; return nil; }
    if (![u containsString:@"://"]) u = [@"https://" stringByAppendingString:u];
    NSURL *p = [NSURL URLWithString:u];
    if (!p.host.length || !([p.scheme isEqualToString:@"http"] || [p.scheme isEqualToString:@"https"])) { if (err) *err = [NSString stringWithFormat:@"“%@” isn't a lobby address.", eg_trim(url)]; return nil; }
    NSString *path = p.path; while ([path hasSuffix:@"/"]) path = [path substringToIndex:path.length - 1];
    return [NSString stringWithFormat:@"%@://%@%@%@", p.scheme, p.host, p.port ? [NSString stringWithFormat:@":%@", p.port] : @"", path ?: @""];
}
static NSInteger eg_lobby_call(NSString *url, NSString *pass, NSString *method, NSString *path, id json, id *body, NSString **err)
{
    NSString *base = eg_lobby_base(url, err); *body = nil;
    if (!base) return 0;
    if (!eg_trim(pass).length) { if (err) *err = @"Type the lobby's passphrase."; return 0; }
    NSInteger st = eg_http(method, [base stringByAppendingString:path], @{@"Authorization": [@"Bearer " stringByAppendingString:eg_trim(pass)]}, json, 20, body, err);
    if (st == 401 && err) *err = @"The lobby didn't accept that passphrase.";
    if (st == 429 && err) *err = @"The lobby says wait a minute: too many wrong passphrases from here.";
    return st;
}
/* the session after a start (202 new, 200 the one running), or nil and *err */
static NSDictionary *eg_lobby_start(NSString *url, NSString *pass, NSString *game, NSString *code, NSString **err)
{
    id body; NSDictionary *b = code.length ? @{@"code": code} : @{};
    NSInteger st = eg_lobby_call(url, pass, @"POST", [@"/v1/sessions/" stringByAppendingString:eg_q(game)], b, &body, err);
    if ((st == 200 || st == 202) && [body isKindOfClass:NSDictionary.class]) return body;
    if (st && st != 401 && st != 429 && err) *err = eg_message(body, [NSString stringWithFormat:@"The lobby couldn't start a server (HTTP %ld).", (long)st]);
    return nil;
}
/* the running session; nil with *err nil when there is none */
static NSDictionary *eg_lobby_session(NSString *url, NSString *pass, NSString *game, NSString **err)
{
    id body; NSInteger st = eg_lobby_call(url, pass, @"GET", [@"/v1/sessions/" stringByAppendingString:eg_q(game)], nil, &body, err);
    if (st == 200 && [body isKindOfClass:NSDictionary.class]) return body;
    if (st == 404 && [body isKindOfClass:NSDictionary.class] && [body[@"error"] isEqual:@"no session"]) { if (err) *err = nil; return nil; }
    if (st && st != 401 && st != 429 && err) *err = eg_message(body, [NSString stringWithFormat:@"The lobby didn't answer (HTTP %ld).", (long)st]);
    return nil;
}
__attribute__((unused)) static BOOL eg_lobby_set_code(NSString *url, NSString *pass, NSString *game, NSString *code)
{
    id body; NSString *e = nil;
    return eg_lobby_call(url, pass, @"PUT", [NSString stringWithFormat:@"/v1/sessions/%@/code", eg_q(game)], @{@"code": code ?: @""}, &body, &e) == 200;
}
/* until the session is ready (it) or failed (nil, *err) */
static NSDictionary *eg_lobby_wait(NSString *url, NSString *pass, NSString *game, NSTimeInterval timeout, BOOL (^cancelled)(void), NSString **err)
{
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:timeout];
    for (;;) {
        if (cancelled && cancelled()) { if (err) *err = @"Cancelled."; return nil; }
        NSString *e = nil; NSDictionary *s = eg_lobby_session(url, pass, game, &e);
        if (!s) { if (err) *err = e ?: @"No server is running at the lobby for this game yet. The host starts one."; return nil; }
        if ([s[@"status"] isEqual:@"ready"] && [s[@"address"] length]) return s;
        if ([s[@"status"] isEqual:@"error"]) { if (err) *err = eg_message(s, @"The server failed to start."); return nil; }
        if (end.timeIntervalSinceNow < 0) { if (err) *err = [NSString stringWithFormat:@"The lobby's server wasn't ready after %d seconds.", (int)timeout]; return nil; }
        for (int k = 0; k < 20 && !(cancelled && cancelled()); k++) usleep(100000);
    }
}

/* ---- the passphrase and token: a JSON file the player alone can read (0600), outside the game's settings ---- */
static NSDictionary *eg_secrets_read(NSString *path)
{
    NSData *d = [NSData dataWithContentsOfFile:path]; id j = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
    NSMutableDictionary *out = [NSMutableDictionary dictionary];
    if ([j isKindOfClass:NSDictionary.class]) for (NSString *k in @[@"passphrase", @"token"]) if ([j[k] isKindOfClass:NSString.class]) out[k] = j[k];
    return out;
}
static BOOL eg_secrets_write(NSString *path, NSDictionary *secrets)
{
    NSMutableDictionary *keep = [NSMutableDictionary dictionary];
    for (NSString *k in @[@"passphrase", @"token"]) if ([secrets[k] isKindOfClass:NSString.class] && [secrets[k] length]) keep[k] = secrets[k];
    [NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    NSData *d = [NSJSONSerialization dataWithJSONObject:keep options:0 error:nil];
    NSString *tmp = [path stringByAppendingString:@".tmp"];
    int fd = open(tmp.fileSystemRepresentation, O_WRONLY | O_CREAT | O_TRUNC, 0600);
    if (fd < 0) return NO;
    BOOL ok = write(fd, d.bytes, d.length) == (ssize_t)d.length; close(fd);
    if (ok) ok = rename(tmp.fileSystemRepresentation, path.fileSystemRepresentation) == 0;
    chmod(path.fileSystemRepresentation, 0600);
    return ok;
}
static NSString *eg_masked(NSString *secret)        /* dots for its length; a long token's last four shown */
{
    NSUInteger n = MIN(secret.length, (NSUInteger)12); if (!n) return @"";
    NSString *dots = [@"" stringByPaddingToLength:n withString:@"•" startingAtIndex:0];
    return secret.length >= 24 ? [dots stringByAppendingString:[secret substringFromIndex:secret.length - 4]] : dots;
}
