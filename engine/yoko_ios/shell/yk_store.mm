#include "yoko_ios/shell/yk_store.h"

#include "yoko_ios/core/yk_store.h"
#include "yoko_ios/core/yk_url.h"

#include <CoreFoundation/CoreFoundation.h>
#include <errno.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#include "net/base/registry_controlled_domains/registry_controlled_domain.h"

#import <Foundation/Foundation.h>
#import <UIKit/UIDevice.h>

@interface YKPage ()
- (instancetype)initWithRecord:(const yk_page *)record;
@end

@interface YKStore ()
- (NSString *)siteKeyForHost:(NSString *)host;
@end

namespace {

static NSString *const searchPrefixes[] = {
    @"https://www.google.com/search?q=",
    @"https://yandex.com/search/?text=",
    @"https://duckduckgo.com/?q=",
    @"https://www.bing.com/search?q=",
};

NSString *DataDirectory(void) {
    const char *environment = getenv("YOKO_DATA");
    if (environment && environment[0])
        return [NSString stringWithUTF8String:environment];
    NSArray *documents =
        NSSearchPathForDirectoriesInDomains(NSDocumentDirectory,
                                            NSUserDomainMask, YES);
    NSString *base = [documents count] ? [documents objectAtIndex:0] : nil;
    return base ? [base stringByAppendingPathComponent:@"Yoko"] : nil;
}

int64_t NowMilliseconds(void) {
    return (int64_t)([[NSDate date] timeIntervalSince1970] * 1000.0);
}

NSString *HostKey(NSString *host) {
    if (![host length])
        return nil;
    char key[256];
    if (yk_host_key([host UTF8String], 0, key, sizeof(key)) != 0)
        return nil;
    return [NSString stringWithUTF8String:key];
}

BOOL PageOperation(yk_status status) {
    if (status == YK_OK)
        return YES;
    fprintf(stderr, "yoko: page store: %s\n", yk_status_name(status));
    return NO;
}

NSArray<YKPage *> *TakePages(yk_status status, yk_pages *pages) {
    NSMutableArray<YKPage *> *rows = nil;
    if (PageOperation(status)) {
        rows = [NSMutableArray arrayWithCapacity:pages->count];
        for (size_t index = 0; index < pages->count; ++index) {
            YKPage *page = [[YKPage alloc] initWithRecord:&pages->items[index]];
            if (!page) {
                fprintf(stderr, "yoko: invalid page at index %zu\n", index);
                continue;
            }
            [rows addObject:page];
            [page release];
        }
    }
    yk_pages_free(pages);
    return rows;
}

NSString *StringFromC(const char *text) {
    return text ? [NSString stringWithUTF8String:text] : @"";
}

}  // namespace

@implementation YKPage

- (instancetype)initWithRecord:(const yk_page *)record {
    self = [super init];
    if (!self)
        return nil;
    _url = record->url ? [[NSString alloc] initWithUTF8String:record->url] : nil;
    if (!_url.length) {
        [self release];
        return nil;
    }
    if (record->title)
        _title = [[NSString alloc] initWithUTF8String:record->title];
    _time = record->time_ms / 1000.0;
    _visits = (NSInteger)MIN(record->visits, (int64_t)NSIntegerMax);
    return self;
}

- (void)dealloc {
    [_url release];
    [_title release];
    [super dealloc];
}

- (NSString *)displayTitle {
    if ([_title length])
        return _title;
    return _url ? _url : @"";
}

@end

@implementation YKStore {
    yk_store *_store;
    dispatch_queue_t _writes;
    NSMutableSet *_sessionCertificates;
}

+ (YKStore *)shared {
    static YKStore *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        shared = [[YKStore alloc] init];
    });
    return shared;
}

- (instancetype)init {
    self = [super init];
    if (!self)
        return nil;
    _writes = dispatch_queue_create("yoko.store.writes", DISPATCH_QUEUE_SERIAL);
    _sessionCertificates = [[NSMutableSet alloc] init];
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [defaults registerDefaults:@{
        @"YKSearchEngine": @0,
        @"YKDesktopByDefault": @NO,
        @"YKAdBlock": @YES,
        @"YKTheme": @(YKThemeLight),
        @"YKClassic": @NO,
        @"YKClassicTheme": @(YKThemeLight),
        @"YKHideToolbarOnScroll": @NO,
        @"YKHomePage": @"",
        @"YKPageZoom": @100,
        @"YKJavascript": @YES,
        @"YKImages": @YES,
        @"YKBlockPopups": @YES,
    }];
    NSString *directory = DataDirectory();
    NSString *path = directory ? [directory stringByAppendingPathComponent:@"yoko.sqlite3"] : nil;
    if (path) {
        mkdir([directory fileSystemRepresentation], 0700);
        if (yk_store_open([path fileSystemRepresentation], &_store) != YK_OK) {
            _store = NULL;
        } else {
            chmod([path fileSystemRepresentation], 0600);
        }
    }
    if (!_store) {
        /* memory keeps the session usable, and the flag tells the interface */
        if (yk_store_open(":memory:", &_store) != YK_OK)
            _store = NULL;
        _storageAvailable = NO;
    } else {
        _storageAvailable = YES;
    }
    return self;
}

#pragma mark - settings

- (NSInteger)searchEngine {
    NSInteger value = [[NSUserDefaults standardUserDefaults] integerForKey:@"YKSearchEngine"];
    return value >= 0 && value < 4 ? value : 0;
}

- (void)setSearchEngine:(NSInteger)value {
    if (value < 0)
        value = 0;
    if (value > 3)
        value = 3;
    [[NSUserDefaults standardUserDefaults] setInteger:value forKey:@"YKSearchEngine"];
}

+ (NSArray *)searchEngineNames {
    return @[ @"Google", @"Yandex", @"DuckDuckGo", @"Bing" ];
}

+ (NSString *)queryForSearchURL:(NSString *)url {
    for (NSString *prefix : searchPrefixes) {
        if (![url hasPrefix:prefix])
            continue;
        NSString *value = [url substringFromIndex:prefix.length];
        NSRange end = [value rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"&#"]];
        if (end.location != NSNotFound)
            value = [value substringToIndex:end.location];
        return [[value stringByReplacingOccurrencesOfString:@"+" withString:@" "]
            stringByReplacingPercentEscapesUsingEncoding:NSUTF8StringEncoding];
    }
    return nil;
}

- (NSString *)searchURLForQuery:(NSString *)query {
    if (!query)
        query = @"";
    CFStringRef escaped = CFURLCreateStringByAddingPercentEscapes(
        NULL, (CFStringRef)query, NULL,
        CFSTR("!*'();:@&=+$,/?%#[]"), kCFStringEncodingUTF8);
    NSInteger engine = [self searchEngine];
    NSString *result = [searchPrefixes[engine] stringByAppendingString:(NSString *)escaped];
    CFRelease(escaped);
    return result;
}

- (BOOL)desktopByDefault {
    return [[NSUserDefaults standardUserDefaults] boolForKey:@"YKDesktopByDefault"];
}

- (void)setDesktopByDefault:(BOOL)value {
    [[NSUserDefaults standardUserDefaults] setBool:value forKey:@"YKDesktopByDefault"];
}

- (BOOL)adBlock {
    return [[NSUserDefaults standardUserDefaults] boolForKey:@"YKAdBlock"];
}

- (void)setAdBlock:(BOOL)value {
    [[NSUserDefaults standardUserDefaults] setBool:value forKey:@"YKAdBlock"];
}

+ (BOOL)classicAvailable {
    NSInteger major = [UIDevice currentDevice].systemVersion.integerValue;
    return yk_classic_available(major);
}

- (BOOL)isClassic {
    return [YKStore classicAvailable] && [[NSUserDefaults standardUserDefaults] boolForKey:@"YKClassic"];
}

- (void)setClassic:(BOOL)classic {
    if (classic && ![YKStore classicAvailable])
        return;
    [[NSUserDefaults standardUserDefaults] setBool:classic forKey:@"YKClassic"];
}

- (YKThemeStyle)theme {
    BOOL classic = self.isClassic;
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSString *key = classic ? @"YKClassicTheme" : @"YKTheme";
    id saved = [defaults objectForKey:key];
    if (!saved)
        return classic ? YKThemeLight : YKThemeSystem;
    NSInteger value = [saved integerValue];
    return yk_theme_allowed(classic, value) ? (YKThemeStyle)value : YKThemeLight;
}

- (void)setTheme:(YKThemeStyle)value {
    BOOL classic = self.isClassic;
    if (!yk_theme_allowed(classic, value))
        return;
    [[NSUserDefaults standardUserDefaults] setInteger:value forKey:classic ? @"YKClassicTheme" : @"YKTheme"];
}

- (BOOL)hideToolbarOnScroll {
    return [[NSUserDefaults standardUserDefaults] boolForKey:@"YKHideToolbarOnScroll"];
}

- (void)setHideToolbarOnScroll:(BOOL)value {
    [[NSUserDefaults standardUserDefaults] setBool:value forKey:@"YKHideToolbarOnScroll"];
}

- (NSString *)homePage {
    return [[NSUserDefaults standardUserDefaults] stringForKey:@"YKHomePage"];
}

- (void)setHomePage:(NSString *)value {
    NSString *trimmed = [value stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    [[NSUserDefaults standardUserDefaults] setObject:(trimmed ? trimmed : @"")
                                              forKey:@"YKHomePage"];
}

- (NSInteger)pageZoom {
    NSInteger value = [[NSUserDefaults standardUserDefaults] integerForKey:@"YKPageZoom"];
    return value >= 25 && value <= 500 ? value : 100;
}

- (void)setPageZoom:(NSInteger)value {
    if (value < 25)
        value = 25;
    if (value > 500)
        value = 500;
    [[NSUserDefaults standardUserDefaults] setInteger:value forKey:@"YKPageZoom"];
}

- (BOOL)javascriptEnabled {
    return [[NSUserDefaults standardUserDefaults] boolForKey:@"YKJavascript"];
}

- (void)setJavascriptEnabled:(BOOL)value {
    [[NSUserDefaults standardUserDefaults] setBool:value forKey:@"YKJavascript"];
}

- (BOOL)imagesEnabled {
    return [[NSUserDefaults standardUserDefaults] boolForKey:@"YKImages"];
}

- (void)setImagesEnabled:(BOOL)value {
    [[NSUserDefaults standardUserDefaults] setBool:value forKey:@"YKImages"];
}

- (BOOL)blockPopups {
    return [[NSUserDefaults standardUserDefaults] boolForKey:@"YKBlockPopups"];
}

- (void)setBlockPopups:(BOOL)value {
    [[NSUserDefaults standardUserDefaults] setBool:value forKey:@"YKBlockPopups"];
}

#pragma mark - site choices

- (BOOL)desktopForHost:(NSString *)host {
    NSString *key = HostKey(host);
    if (!key || !_store)
        return [self desktopByDefault];
    int value = 0;
    int found = 0;
    if (yk_store_site_get(_store, [key UTF8String], YK_SITE_DESKTOP, &value, &found) != YK_OK || !found)
        return [self desktopByDefault];
    return value != 0;
}

- (BOOL)setDesktop:(BOOL)desktop forHost:(NSString *)host {
    NSString *key = HostKey(host);
    if (!key || !_store)
        return NO;
    return yk_store_site_set(_store, [key UTF8String], YK_SITE_DESKTOP,
                             desktop ? 1 : 0, NowMilliseconds()) == YK_OK;
}

- (BOOL)adBlockForHost:(NSString *)host {
    NSString *key = HostKey(host);
    if (!key || !_store)
        return [self adBlock];
    int value = 0;
    int found = 0;
    if (yk_store_site_get(_store, [key UTF8String], YK_SITE_ADS, &value, &found) != YK_OK || !found)
        return [self adBlock];
    return [self adBlock] && value != 0;
}

- (BOOL)setAdBlock:(BOOL)block forHost:(NSString *)host {
    NSString *key = HostKey(host);
    if (!key || !_store)
        return NO;
    return yk_store_site_set(_store, [key UTF8String], YK_SITE_ADS,
                             block ? 1 : 0, NowMilliseconds()) == YK_OK;
}

- (NSString *)siteKeyForHost:(NSString *)host {
    NSString *key = HostKey(host);
    if (!key)
        return nil;
    std::string domain = net::registry_controlled_domains::GetDomainAndRegistry(
        [key UTF8String],
        net::registry_controlled_domains::INCLUDE_PRIVATE_REGISTRIES);
    return domain.empty() ? key : StringFromC(domain.c_str());
}

- (BOOL)certificateTrustedForHost:(NSString *)host {
    NSString *key = HostKey(host);
    if (!key)
        return NO;
    if ([_sessionCertificates containsObject:key])
        return YES;
    if (!_store)
        return NO;
    yk_site_entries entries = {0};
    if (yk_store_site_list(_store, YK_SITE_CERT, &entries) != YK_OK)
        return NO;
    BOOL trusted = NO;
    for (size_t index = 0; index < entries.count && !trusted; ++index) {
        if (entries.items[index].value &&
            yk_host_in_domain([key UTF8String], 0, entries.items[index].host, 0))
            trusted = YES;
    }
    yk_site_entries_free(&entries);
    return trusted;
}

- (void)allowCertificateOnceForHost:(NSString *)host {
    NSString *key = HostKey(host);
    if (key)
        [_sessionCertificates addObject:key];
}

- (BOOL)trustCertificateForHost:(NSString *)host {
    NSString *key = [self siteKeyForHost:host];
    if (!key || !_store)
        return NO;
    return yk_store_site_set(_store, [key UTF8String], YK_SITE_CERT, 1,
                             NowMilliseconds()) == YK_OK;
}

- (BOOL)removeCertificateForHost:(NSString *)host {
    NSString *key = [self siteKeyForHost:host];
    if (!key || !_store)
        return NO;
    [_sessionCertificates removeObject:key];
    return yk_store_site_remove(_store, [key UTF8String], YK_SITE_CERT) == YK_OK;
}

- (NSArray *)certificateHosts {
    if (!_store)
        return @[];
    yk_site_entries entries = {0};
    if (yk_store_site_list(_store, YK_SITE_CERT, &entries) != YK_OK)
        return @[];
    NSMutableArray *result = [NSMutableArray array];
    for (size_t index = 0; index < entries.count; ++index) {
        if (entries.items[index].value)
            [result addObject:StringFromC(entries.items[index].host)];
    }
    yk_site_entries_free(&entries);
    return result;
}

- (NSArray *)adBlockExceptions {
    if (!_store)
        return @[];
    yk_site_entries entries = {0};
    if (yk_store_site_list(_store, YK_SITE_ADS, &entries) != YK_OK)
        return @[];
    NSMutableArray *result = [NSMutableArray array];
    for (size_t index = 0; index < entries.count; ++index) {
        if (!entries.items[index].value)
            [result addObject:StringFromC(entries.items[index].host)];
    }
    yk_site_entries_free(&entries);
    return result;
}

#pragma mark - engine files

static NSString *DisabledFeaturePath(YKEngineFeature feature) {
    switch (feature) {
    case YKEngineJIT:
        return [DataDirectory() stringByAppendingPathComponent:@"jitless"];
    case YKEngineGraphics:
        return [DataDirectory() stringByAppendingPathComponent:@"nogpu"];
    }
    return nil;
}

- (BOOL)engineFeatureEnabled:(YKEngineFeature)feature {
    NSString *path = DisabledFeaturePath(feature);
    return path && ![[NSFileManager defaultManager] fileExistsAtPath:path];
}

- (BOOL)setEngineFeature:(YKEngineFeature)feature enabled:(BOOL)enabled {
    NSString *path = DisabledFeaturePath(feature);
    if (!path)
        return NO;
    if (!enabled)
        return [[NSFileManager defaultManager] createFileAtPath:path contents:nil attributes:nil];
    const char *name = path.fileSystemRepresentation;
    return name && (unlink(name) == 0 || errno == ENOENT);
}

- (NSString *)logPathForRun:(NSUInteger)run {
    NSArray *names = @[@"yoko.log", @"yoko.previous.log", @"yoko.previous-2.log", @"yoko.previous-3.log"];
    if (run >= names.count)
        return nil;
    return [DataDirectory() stringByAppendingPathComponent:[names objectAtIndex:run]];
}

- (BOOL)clearLogForRun:(NSUInteger)run {
    NSString *path = [self logPathForRun:run];
    return path && truncate(path.fileSystemRepresentation, 0) == 0;
}

- (NSString *)logForRun:(NSUInteger)run {
    NSString *path = [self logPathForRun:run];
    if (!path)
        return nil;
    FILE *file = fopen(path.fileSystemRepresentation, "rb");
    if (!file)
        return errno == ENOENT ? @"" : nil;
    const NSUInteger limit = 65536;
    struct stat status;
    if (fstat(fileno(file), &status) != 0 || !S_ISREG(status.st_mode)) {
        fclose(file);
        return nil;
    }
    off_t start = MAX(0, status.st_size - (off_t)limit);
    NSMutableData *data = [NSMutableData dataWithLength:limit];
    BOOL failed = fseeko(file, start, SEEK_SET) != 0;
    size_t count = failed ? 0 : fread(data.mutableBytes, 1, limit, file);
    failed = failed || ferror(file);
    if (fclose(file) != 0 || failed)
        return nil;
    [data setLength:count];
    NSString *text = [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease];
    if (!text)
        text = [[[NSString alloc] initWithData:data encoding:NSISOLatin1StringEncoding] autorelease];
    if (start > 0) {
        NSRange newline = [text rangeOfString:@"\n"];
        if (newline.location == NSNotFound)
            return @"";
        text = [text substringFromIndex:NSMaxRange(newline)];
    }
    return text ? text : @"";
}

#pragma mark - history, bookmarks, closed tabs

- (BOOL)saveURL:(NSString *)url title:(NSString *)title inList:(YKPagesMode)mode {
    if (!_store || !url.length)
        return NO;
    auto add = yk_store_history_add;
    switch (mode) {
    case YKPagesHistory: break;
    case YKPagesBookmarks: add = yk_store_bookmark_add; break;
    case YKPagesRecent: add = yk_store_closed_add; break;
    default: return NO;
    }
    return PageOperation(add(_store, url.UTF8String, title.UTF8String, NowMilliseconds()));
}

- (void)recordURL:(NSString *)url title:(NSString *)title newVisit:(BOOL)visit {
    if (!_store || !url.length)
        return;
    int64_t time = NowMilliseconds();
    dispatch_async(_writes, ^{
        @autoreleasepool {
            if (visit)
                PageOperation(yk_store_history_add(_store, url.UTF8String, title.UTF8String, time));
            else
                PageOperation(yk_store_history_title(_store, url.UTF8String, title.UTF8String));
        }
    });
}

- (void)enqueueTabs:(NSArray *)tabs selected:(NSInteger)selected onFailure:(void (^)(void))failure {
    dispatch_async(_writes, ^{
        @autoreleasepool {
            if (![self saveTabs:tabs selected:selected])
                dispatch_async(dispatch_get_main_queue(), failure);
        }
    });
}

- (void)flushWrites {
    // Reads and privacy actions must observe all earlier navigation events.
    dispatch_sync(_writes, ^{});
}

- (BOOL)removeURL:(NSString *)url from:(YKPagesMode)mode {
    if (!_store || !url.length)
        return NO;
    const char *key = url.UTF8String;
    switch (mode) {
    case YKPagesHistory:
        [self flushWrites];
        return PageOperation(yk_store_history_remove(_store, key));
    case YKPagesBookmarks: return PageOperation(yk_store_bookmark_remove(_store, key));
    case YKPagesRecent: return PageOperation(yk_store_closed_remove(_store, key));
    }
    return NO;
}

- (BOOL)clearPagesIn:(YKPagesMode)mode {
    if (!_store)
        return NO;
    switch (mode) {
    case YKPagesRecent: return PageOperation(yk_store_closed_clear(_store));
    case YKPagesBookmarks: return PageOperation(yk_store_bookmark_clear(_store));
    case YKPagesHistory: break;
    default: return NO;
    }
    [self flushWrites];
    if (!PageOperation(yk_store_history_clear(_store)))
        return NO;
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [defaults removeObjectForKey:@"YKSiteOrder"];
    [defaults removeObjectForKey:@"YKHiddenSites"];
    return YES;
}

- (NSArray<YKPage *> *)pagesIn:(YKPagesMode)mode {
    if (!_store)
        return nil;
    yk_pages pages = {};
    switch (mode) {
    case YKPagesHistory:
        return [self latestVisits:1000];
    case YKPagesBookmarks:
        return TakePages(yk_store_bookmark_list(_store, 0, YK_STORE_BOOKMARK_LIMIT, &pages), &pages);
    case YKPagesRecent:
        return TakePages(yk_store_closed_list(_store, &pages), &pages);
    }
    return nil;
}

- (NSArray<YKPage *> *)latestVisits:(NSUInteger)limit {
    if (!_store)
        return @[];
    yk_pages pages = {0};
    [self flushWrites];
    yk_status status = yk_store_history_list(_store, 0, limit, &pages);
    return TakePages(status, &pages);
}

- (NSArray<YKPage *> *)mostVisited:(NSUInteger)limit {
    if (!_store)
        return @[];
    yk_pages pages = {0};
    [self flushWrites];
    yk_status status = yk_store_history_most_visited(_store, limit, &pages);
    return TakePages(status, &pages);
}

- (NSArray<YKPage *> *)suggestionsForQuery:(NSString *)query limit:(NSUInteger)limit
                                operation:(NSOperation *)operation {
    if (!_store)
        return @[];
    yk_pages pages = {0};
    [self flushWrites];
    auto cancelled = [](void *context) -> int { return [(NSOperation *)context isCancelled]; };
    yk_status status = yk_store_suggest_until(_store, query.UTF8String, limit, &pages,
                                             cancelled, operation);
    if (status == YK_ERR_BUSY && operation.cancelled)
        return @[];
    return TakePages(status, &pages);
}

- (BOOL)isBookmarked:(NSString *)url {
    if (!_store || ![url length] || [url lengthOfBytesUsingEncoding:NSUTF8StringEncoding] >= YK_STORE_URL_MAX)
        return NO;
    int found = 0;
    yk_status status = yk_store_bookmark_contains(_store, [url UTF8String], &found);
    if (status != YK_OK)
        fprintf(stderr, "yoko: bookmark lookup failed: %s\n", yk_status_name(status));
    return found ? YES : NO;
}

#pragma mark - tabs and the run marker

- (BOOL)saveTabs:(NSArray *)tabs selected:(NSInteger)selected {
    if (!_store || [tabs count] > YK_STORE_TAB_LIMIT)
        return NO;
    yk_tab *records = (yk_tab *)calloc([tabs count] ? [tabs count] : 1, sizeof(*records));
    if (!records)
        return NO;
    BOOL valid = selected >= 0 && (([tabs count] == 0 && selected == 0) ||
                                   (selected < (NSInteger)[tabs count]));
    for (NSUInteger index = 0; index < [tabs count] && valid; ++index) {
        id entry = [tabs objectAtIndex:index];
        if (![entry isKindOfClass:[NSDictionary class]]) {
            valid = NO;
            break;
        }
        NSString *url = [entry objectForKey:@"url"];
        NSString *title = [entry objectForKey:@"title"];
        if (![url isKindOfClass:[NSString class]] ||
            ![title isKindOfClass:[NSString class]]) {
            valid = NO;
            break;
        }
        NSData *preview = [entry objectForKey:@"preview"];
        if (preview && ![preview isKindOfClass:[NSData class]]) {
            valid = NO;
            break;
        }
        records[index].preview = (unsigned char *)preview.bytes;
        records[index].preview_size = preview.length;
        records[index].group_id = [[entry objectForKey:@"group"] unsignedIntValue];
        records[index].url = (char *)[url UTF8String];
        records[index].title = (char *)[title UTF8String];
    }
    BOOL saved = valid &&
        yk_store_tabs_save(_store, records, [tabs count], (size_t)selected) == YK_OK;
    free(records);
    return saved;
}

- (NSArray *)savedTabsWithSelection:(NSInteger *)selected {
    *selected = 0;
    if (!_store)
        return @[];
    yk_tabs tabs = {0};
    if (yk_store_tabs_load(_store, &tabs) != YK_OK)
        return @[];
    NSMutableArray *result = [NSMutableArray arrayWithCapacity:tabs.count];
    for (size_t index = 0; index < tabs.count; ++index) {
        yk_tab *tab = &tabs.items[index];
        NSMutableDictionary *entry = [NSMutableDictionary dictionaryWithObjectsAndKeys:
            @(tab->group_id), @"group", StringFromC(tab->url), @"url",
            StringFromC(tab->title), @"title", nil];
        if (tab->preview_size)
            [entry setObject:[NSData dataWithBytes:tab->preview length:tab->preview_size] forKey:@"preview"];
        [result addObject:entry];
    }
    *selected = (NSInteger)tabs.selected;
    yk_tabs_free(&tabs);
    return result;
}

- (BOOL)lastRunEndedAtStart {
    if (!_store)
        return NO;
    int interrupted = 0;
    return yk_store_run_check(_store, &interrupted) == YK_OK && interrupted;
}

- (void)beginRun {
    if (_store)
        yk_store_run_begin(_store, NowMilliseconds());
}

- (void)markRunStable {
    if (_store)
        yk_store_run_stable(_store);
}

- (void)dealloc {
    if (_store)
        yk_store_close(_store);
    dispatch_release(_writes);
    [_sessionCertificates release];
    [super dealloc];
}

@end
