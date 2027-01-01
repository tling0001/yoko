#ifndef YOKO_IOS_SHELL_YK_STORE_H
#define YOKO_IOS_SHELL_YK_STORE_H

#import <Foundation/Foundation.h>

#include "yoko_ios/shell/yk_appearance.h"

typedef enum {
    YKEngineJIT,
    YKEngineGraphics
} YKEngineFeature;

typedef enum {
    YKPagesHistory = 0,
    YKPagesBookmarks = 1,
    YKPagesRecent = 2
} YKPagesMode;

/* a page of history, a bookmark or a closed tab */
@interface YKPage : NSObject
@property(nonatomic, readonly, copy) NSString *url;
@property(nonatomic, readonly, copy) NSString *title;
@property(nonatomic, readonly) NSTimeInterval time;
@property(nonatomic, readonly) NSInteger visits;
- (NSString *)displayTitle;
@end

@interface YKStore : NSObject

+ (YKStore *)shared;
+ (BOOL)classicAvailable;

/* false when the database could only be opened in memory */
@property(nonatomic, readonly, assign) BOOL storageAvailable;

/* settings: all are main-thread values except the site queries */
@property(nonatomic, assign) NSInteger searchEngine;
@property(nonatomic, assign) BOOL desktopByDefault;
@property(nonatomic, assign) BOOL adBlock;
@property(nonatomic, assign, getter=isClassic) BOOL classic;
@property(nonatomic, assign) YKThemeStyle theme;
@property(nonatomic, assign) BOOL hideToolbarOnScroll;
@property(nonatomic, copy) NSString *homePage;
@property(nonatomic, assign) NSInteger pageZoom;
@property(nonatomic, assign) BOOL javascriptEnabled;
@property(nonatomic, assign) BOOL imagesEnabled;
@property(nonatomic, assign) BOOL blockPopups;

+ (NSArray *)searchEngineNames;
+ (NSString *)queryForSearchURL:(NSString *)url;
- (NSString *)searchURLForQuery:(NSString *)query;

- (BOOL)desktopForHost:(NSString *)host;
- (BOOL)setDesktop:(BOOL)desktop forHost:(NSString *)host;
- (BOOL)adBlockForHost:(NSString *)host;
- (BOOL)setAdBlock:(BOOL)block forHost:(NSString *)host;

- (BOOL)certificateTrustedForHost:(NSString *)host;
- (void)allowCertificateOnceForHost:(NSString *)host;
- (BOOL)trustCertificateForHost:(NSString *)host;
- (BOOL)removeCertificateForHost:(NSString *)host;
- (NSArray *)certificateHosts;

- (NSArray *)adBlockExceptions;

- (BOOL)engineFeatureEnabled:(YKEngineFeature)feature;
- (BOOL)setEngineFeature:(YKEngineFeature)feature enabled:(BOOL)enabled;

- (NSString *)logForRun:(NSUInteger)run;
- (BOOL)clearLogForRun:(NSUInteger)run;

- (BOOL)saveURL:(NSString *)url title:(NSString *)title inList:(YKPagesMode)mode;
- (BOOL)removeURL:(NSString *)url from:(YKPagesMode)mode;
- (BOOL)clearPagesIn:(YKPagesMode)mode;
- (NSArray<YKPage *> *)pagesIn:(YKPagesMode)mode;
- (BOOL)isBookmarked:(NSString *)url;
- (void)recordURL:(NSString *)url title:(NSString *)title newVisit:(BOOL)visit;
- (void)flushWrites;
- (void)enqueueTabs:(NSArray *)tabs selected:(NSInteger)selected onFailure:(void (^)(void))failure;
- (NSArray<YKPage *> *)latestVisits:(NSUInteger)limit;
- (NSArray<YKPage *> *)mostVisited:(NSUInteger)limit;
- (NSArray<YKPage *> *)suggestionsForQuery:(NSString *)query limit:(NSUInteger)limit
                                operation:(NSOperation *)operation;

- (BOOL)saveTabs:(NSArray *)tabs selected:(NSInteger)selected;
- (NSArray *)savedTabsWithSelection:(NSInteger *)selected;

- (BOOL)lastRunEndedAtStart;
- (void)beginRun;
- (void)markRunStable;

@end

#endif
