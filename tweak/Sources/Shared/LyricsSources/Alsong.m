// ALSong, the Korean desktop player's catalog: SOAP over plain HTTP, its only transport, answering
// LRC that stacks the original, a pronunciation and a Korean translation on one stamp. The first is
// the sung line, the others become its pronunciation and translation, so a Japanese song reads as
// ALSong shows it: three lines to a row. Envelope and client key as the ALSong client sends them.
#import "Core/SGCore.h"
#import "LyricsSources.h"

static NSString *const kAlsongEndpoint = @"http://lyrics.alsong.co.kr/alsongwebservice/service1.asmx";
// The client key every ALSong build sends; not a user credential.
static NSString *const kAlsongEncData =
    @"7c2d15b8f51ac2f3b2a37d7a445c3158455defb8a58d621eb77a3ff8ae4921318e49cefe24e515f79892a4c29c9a3e20"
    @"4358698c1cfe79c151c04f9561e945096ccd1d1c0a8d8f265a2f3fa7995939b21d8f663b246bbc433c7589da7e680475"
    @"24b80e16f9671b6ea0faaf9d6cde1b7dbcf1b89aa8a1d67a8bbc566664342e12";
// How many of the best named matches are downloaded to be held against the track's length.
static const NSUInteger kAlsongCandidates = 3;
// A sheet may end this far past the track and still be the same recording (outro stamps).
static const NSInteger kAlsongOverrunMs = 8000;

@interface SGAlsongXML : NSObject <NSXMLParserDelegate>
@property (nonatomic) NSMutableArray<NSMutableDictionary *> *items;
@property (nonatomic) NSMutableDictionary *fields;
@property (nonatomic) NSMutableDictionary *item;
@property (nonatomic) NSMutableString *text;
@property (nonatomic) NSUInteger nodes;
@property (nonatomic) BOOL fault;
@end
@implementation SGAlsongXML
- (void)parser:(NSXMLParser *)parser didStartElement:(NSString *)name namespaceURI:(NSString *)uri qualifiedName:(NSString *)qualified attributes:(NSDictionary *)attributes {
    if (++self.nodes > 20000) { [parser abortParsing]; return; }
    if ([name hasSuffix:@"Fault"]) self.fault = YES;
    if ([name isEqualToString:@"ST_SEARCHLYRIC_LIST"]) {
        if (self.items.count >= 200) { [parser abortParsing]; return; }
        self.item = [NSMutableDictionary dictionary];
    }
    self.text = [NSMutableString string];
}
- (void)parser:(NSXMLParser *)parser foundCharacters:(NSString *)text {
    if (self.text.length + text.length > 262144) { [parser abortParsing]; return; }
    [self.text appendString:text];
}
- (void)parser:(NSXMLParser *)parser foundCDATA:(NSData *)data {
    NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if (!text) { [parser abortParsing]; return; }
    [self parser:parser foundCharacters:text];
}
- (void)parser:(NSXMLParser *)parser didEndElement:(NSString *)name namespaceURI:(NSString *)uri qualifiedName:(NSString *)qualified {
    if ([name isEqualToString:@"ST_SEARCHLYRIC_LIST"]) {
        if (self.item) [self.items addObject:self.item];
        self.item = nil;
    } else if (self.text) {
        NSMutableDictionary *into = self.item ?: self.fields;
        if (!into[name]) into[name] = [self.text copy];
    }
    self.text = nil;
}
@end

static SGAlsongXML *alsongXML(NSData *data) {
    if (!data.length || data.length > 2 * 1024 * 1024) return nil;
    // No DTDs: disabling external resolution alone still permits internal entity expansion.
    NSString *source = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if (!source || [source rangeOfString:@"<!DOCTYPE" options:NSCaseInsensitiveSearch].location != NSNotFound) return nil;
    SGAlsongXML *reader = [SGAlsongXML new];
    reader.items = [NSMutableArray array];
    reader.fields = [NSMutableDictionary dictionary];
    NSXMLParser *parser = [[NSXMLParser alloc] initWithData:data];
    parser.shouldResolveExternalEntities = NO;
    parser.delegate = reader;
    return [parser parse] && !reader.fault ? reader : nil;
}

static NSData *alsongEnvelope(NSString *action, NSString *ns, NSArray<NSArray<NSString *> *> *parameters) {
    NSMutableString *xml = [NSMutableString stringWithString:
        @"<?xml version=\"1.0\" encoding=\"utf-8\"?>"
        @"<soap:Envelope xmlns:xsi=\"http://www.w3.org/2001/XMLSchema-instance\" "
        @"xmlns:xsd=\"http://www.w3.org/2001/XMLSchema\" xmlns:soap=\"http://schemas.xmlsoap.org/soap/envelope/\">"];
    [xml appendFormat:@"<soap:Body><%@ xmlns=\"%@\"><encData>%@</encData>", action, ns, kAlsongEncData];
    for (NSArray<NSString *> *pair in parameters) {
        NSString *value = [pair[1] stringByReplacingOccurrencesOfString:@"]]>" withString:@"]]]]><![CDATA[>"];
        [xml appendFormat:@"<%@><![CDATA[%@]]></%@>", pair[0], value, pair[0]];
    }
    [xml appendFormat:@"</%@></soap:Body></soap:Envelope>", action];
    return [xml dataUsingEncoding:NSUTF8StringEncoding];
}

// The service answers under either namespace depending on the mirror; the first one first.
static void alsongCall(SGLyricsRequestContext *context, NSString *action, NSArray *parameters, NSUInteger namespaceIndex,
                       id (^transform)(SGAlsongXML *), void (^done)(id)) {
    NSArray *namespaces = @[@"ALSongWebServer", @"ALSongWebService"];
    NSString *ns = namespaces[namespaceIndex];
    NSDictionary *headers = @{@"Content-Type": @"text/xml; charset=utf-8", @"User-Agent": @"gSOAP/2.7",
                              @"SOAPAction": [NSString stringWithFormat:@"%@/%@", ns, action]};
    SGLyricsSourceRequestIn(context, [NSURL URLWithString:kAlsongEndpoint], headers, alsongEnvelope(action, ns, parameters),
        ^(NSData *data, NSInteger status) {
        if (context.cancelled) { done(nil); return; }
        SGLyricsTransform(^id {
            SGAlsongXML *reader = status == 200 ? alsongXML(data) : nil;
            return reader ? (transform(reader) ?: NSNull.null) : nil;
        }, ^(id result) {
            if (!result && namespaceIndex + 1 < namespaces.count) alsongCall(context, action, parameters, namespaceIndex + 1, transform, done);
            else done(result == NSNull.null ? nil : result);
        });
    });
}

// ALSong's LRC as lines: every text on a stamp, in order. `<br>` counts as a line break, which some
// older sheets use instead of newlines.
static NSArray<NSDictionary *> *alsongRows(NSString *lrc) {
    if (lrc.length > 262144) return nil;
    NSString *body = [lrc stringByReplacingOccurrencesOfString:@"<br\\s*/?>" withString:@"\n"
        options:NSRegularExpressionSearch | NSCaseInsensitiveSearch range:NSMakeRange(0, lrc.length)];
    NSArray<NSString *> *rows = [body componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet];
    if (rows.count > 12000) return nil;
    NSMutableDictionary<NSNumber *, NSMutableArray<NSString *> *> *byStamp = [NSMutableDictionary dictionary];
    for (NSString *row in rows) {
        NSArray<NSTextCheckingResult *> *stamps = [SGLyricsLRCStamp() matchesInString:row options:0 range:NSMakeRange(0, row.length)];
        if (!stamps.count) continue;
        NSString *text = [[row substringFromIndex:NSMaxRange(stamps.lastObject.range)]
            stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (text.length > 4096) return nil;
        for (NSTextCheckingResult *stamp in stamps) {
            NSInteger at = SGLyricsLRCStampMs(row, stamp);
            if (at < 0 || at > SGKaraokeMaxTimeMs) return nil;
            NSMutableArray *texts = byStamp[@(at)];
            if (!texts) byStamp[@(at)] = texts = [NSMutableArray array];
            if (text.length && ![texts containsObject:text]) [texts addObject:text];
        }
    }
    NSMutableArray *sorted = [NSMutableArray array];
    for (NSNumber *at in [byStamp.allKeys sortedArrayUsingSelector:@selector(compare:)])
        [sorted addObject:@{@"at": at, @"texts": byStamp[at]}];
    return sorted;
}

SGLyricsResult *SGAlsongResult(NSString *lrc) {
    NSArray<NSDictionary *> *rows = alsongRows(lrc);
    if (!rows.count) return nil;
    NSMutableArray *starts = [NSMutableArray array], *texts = [NSMutableArray array];
    NSMutableDictionary<NSNumber *, NSArray<NSString *> *> *extras = [NSMutableDictionary dictionary];
    BOOL sung = NO;
    for (NSDictionary *row in rows) {
        NSArray<NSString *> *said = row[@"texts"];
        [starts addObject:row[@"at"]];
        [texts addObject:said.firstObject ?: @""];
        sung |= said.count > 0;
        if (said.count > 1) extras[row[@"at"]] = [said subarrayWithRange:NSMakeRange(1, said.count - 1)];
    }
    if (!sung) return nil;
    NSArray<SGKaraokeLine *> *lines = SGKaraokeEstimatedLines(starts, texts);
    for (SGKaraokeLine *line in lines) {
        NSArray<NSString *> *more = extras[@(line.start)];
        if (!more.count) continue;
        // Original, pronunciation, translation; a sheet with only two lines translates.
        if (more.count >= 2) line.pronunciation = SGLyricsPronunciation(nil, more[0], line);
        line.translation = more.lastObject;
        line.translationLanguage = @"ko";
    }
    return SGLyricsResultWithLines(lines, @"ALSong");
}

#pragma mark - what ALSong is asked

NSString *SGAlsongSearchTitle(NSString *title) {
    static NSRegularExpression *bracketed, *trailing, *gloss, *otherScript;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // (feat. X), [ft. X], (with X), (prod. X), and the full-width and lenticular brackets.
        bracketed = [NSRegularExpression regularExpressionWithPattern:
            @"(?i)\\s*[\\(\\[（【〔]\\s*(?:feat|ft|featuring|with|prod)\\b[^\\)\\]）】〕]*[\\)\\]）】〕]" options:0 error:nil];
        // "feat. X" or "feat.X" running to the end, not the "ft" inside a word.
        trailing = [NSRegularExpression regularExpressionWithPattern:
            @"(?i)\\s*(?<![\\p{L}\\p{N}])(?:feat|ft|featuring)(?:\\.\\s*|\\s+).*$" options:0 error:nil];
        // "未完成タイムリミッター - Mikansei Time": a wholly Latin name after one in another script.
        gloss = [NSRegularExpression regularExpressionWithPattern:
            @"\\s+[-–—~/|]\\s+[\\p{Script=Latin}\\p{N}\\s'’!?.,:&()\\[\\]-]+$" options:0 error:nil];
        otherScript = [NSRegularExpression regularExpressionWithPattern:
            @"[\\p{Script=Han}\\p{Script=Hiragana}\\p{Script=Katakana}\\p{Script=Hangul}]" options:0 error:nil];
    });
    NSString *name = title ?: @"";
    for (NSRegularExpression *credit in @[bracketed, trailing])
        name = [credit stringByReplacingMatchesInString:name options:0 range:NSMakeRange(0, name.length) withTemplate:@""];
    NSTextCheckingResult *tail = [gloss firstMatchInString:name options:0 range:NSMakeRange(0, name.length)];
    if (tail) {
        NSString *head = [name substringToIndex:tail.range.location];
        if ([otherScript numberOfMatchesInString:head options:0 range:NSMakeRange(0, head.length)]) name = head;
    }
    name = [name stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    // A title that was only packaging is asked as it was given.
    return name.length ? name : [title ?: @"" stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}

// A hit by title alone is only the track when its length is this close.
static const NSInteger kCatalogSlackMs = 5000;

// Apple's catalogue spelling of the track (the lyrs-eggsong plugin's Shazam step, through the
// public iTunes Search API): Spotify shows a Korean listener "나나오 아카리" where ALSong files
// "ナナヲアカリ". Title and artist first, trusting the top hit; then the title alone, only
// believed when its length matches. done(nil, nil) when nothing is found. Main queue.
static void alsongCatalogName(SGLyricsRequestContext *context, NSString *title, NSString *artist, NSInteger trackMs,
                              void (^done)(NSString *, NSString *)) {
    static NSRegularExpression *kana;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ kana = [NSRegularExpression regularExpressionWithPattern:@"[\\p{Script=Hiragana}\\p{Script=Katakana}]" options:0 error:nil]; });
    NSString *both = [NSString stringWithFormat:@"%@ %@", title, artist ?: @""];
    BOOL japanese = [kana numberOfMatchesInString:both options:0 range:NSMakeRange(0, both.length)] > 0;
    NSArray *countries = japanese ? @[@"JP", @"KR"] : @[@"KR", @"JP", @"US"];
    NSMutableArray<NSArray *> *asks = [NSMutableArray array];   // @[term, titleOnly, country]
    if (artist.length) for (NSString *country in countries) [asks addObject:@[both, @NO, country]];
    if (trackMs > 0) for (NSString *country in countries) [asks addObject:@[title, @YES, country]];
    __block void (^next)(NSUInteger);
    __block __weak void (^weakNext)(NSUInteger);
    weakNext = next = ^(NSUInteger index) {
        if (index >= asks.count || context.cancelled) { done(nil, nil); return; }
        NSArray *ask = asks[index];
        NSURLComponents *url = [NSURLComponents componentsWithString:@"https://itunes.apple.com/search"];
        url.queryItems = @[[NSURLQueryItem queryItemWithName:@"term" value:ask[0]],
                           [NSURLQueryItem queryItemWithName:@"media" value:@"music"],
                           [NSURLQueryItem queryItemWithName:@"entity" value:@"song"],
                           [NSURLQueryItem queryItemWithName:@"limit" value:@"10"],
                           [NSURLQueryItem queryItemWithName:@"country" value:ask[2]]];
        void (^again)(NSUInteger) = weakNext;
        SGLyricsSourceRequestIn(context, url.URL, @{@"Accept": @"application/json"}, nil, ^(NSData *data, NSInteger status) {
            NSDictionary *reply = status == 200 && data.length < 2000000 ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
            NSArray *songs = [reply isKindOfClass:NSDictionary.class] && [reply[@"results"] isKindOfClass:NSArray.class] ? reply[@"results"] : @[];
            NSDictionary *pick = nil;
            for (NSDictionary *song in songs) {
                if (![song isKindOfClass:NSDictionary.class] || ![song[@"trackName"] isKindOfClass:NSString.class]) continue;
                NSInteger length = [song[@"trackTimeMillis"] respondsToSelector:@selector(integerValue)] ? [song[@"trackTimeMillis"] integerValue] : 0;
                if (trackMs <= 0 || labs(length - trackMs) <= kCatalogSlackMs) { pick = song; break; }
            }
            if (!pick && ![ask[1] boolValue]) {
                for (NSDictionary *song in songs)
                    if ([song isKindOfClass:NSDictionary.class] && [song[@"trackName"] isKindOfClass:NSString.class]) { pick = song; break; }
            }
            if (pick) {
                NSString *name = SGAlsongSearchTitle(pick[@"trackName"]);
                NSString *by = [pick[@"artistName"] isKindOfClass:NSString.class] ? pick[@"artistName"] : @"";
                done(name, by);
                return;
            }
            if (again) again(index + 1);
        });
    };
    next(0);
}

static NSInteger lastStampMs(SGLyricsResult *result) {
    return result.karaokeLines.count ? result.karaokeLines.lastObject.start : 0;
}

static NSInteger alsongScore(NSDictionary *record, NSString *title, NSString *artist) {
    NSString *t = SGLyricsMatchKey(record[@"title"] ?: @""), *a = SGLyricsMatchKey(record[@"artist"] ?: @"");
    NSString *goalT = SGLyricsMatchKey(title ?: @""), *goalA = SGLyricsMatchKey(SGLyricsLeadArtist(artist ?: @"") ?: @"");
    NSInteger score = 0;
    if (t.length && goalT.length) {
        if ([t isEqualToString:goalT]) score += 50;
        else if ([t containsString:goalT] || [goalT containsString:t]) score += 20;
    }
    if (a.length && goalA.length) {
        if ([a isEqualToString:goalA]) score += 30;
        else if ([a containsString:goalA] || [goalA containsString:a]) score += 10;
    }
    return score;
}

// One search, its matches as records best first: id, title, artist, album (NSString, maybe empty).
static void alsongSearchIn(SGLyricsRequestContext *context, NSString *title, NSString *artist, void (^done)(NSArray<NSDictionary *> *)) {
    alsongCall(context, @"GetResembleLyricList2", @[@[@"title", title ?: @""], @[@"artist", artist ?: @""], @[@"pageNo", @"1"]], 0,
        ^id(SGAlsongXML *reader) {
            NSMutableArray *records = [NSMutableArray array];
            NSMutableSet *seen = [NSMutableSet set];
            for (NSDictionary *item in reader.items) {
                NSString *identifier = SGLyricsDecimalID(item[@"lyricID"]);
                if (!identifier || [seen containsObject:identifier]) continue;
                [seen addObject:identifier];
                [records addObject:@{@"id": identifier, @"title": item[@"title"] ?: @"",
                                     @"artist": item[@"artist"] ?: @"", @"album": item[@"album"] ?: @""}];
            }
            [records sortWithOptions:NSSortStable usingComparator:^NSComparisonResult(NSDictionary *x, NSDictionary *y) {
                return [@(alsongScore(y, title, artist)) compare:@(alsongScore(x, title, artist))];
            }];
            return records;
        }, ^(NSArray *records) { done(records ?: @[]); });
}

// The title and artist first; when they find nothing, the title alone, as the ALSong client does: a
// channel name is very often not how ALSong spells the artist.
static void alsongSpelled(SGLyricsRequestContext *context, NSString *title, NSString *artist, void (^done)(NSArray<NSDictionary *> *)) {
    alsongSearchIn(context, title, artist, ^(NSArray *records) {
        if (records.count || !artist.length || context.cancelled) { done(records); return; }
        alsongSearchIn(context, title, @"", ^(NSArray *alone) {
            NSMutableArray *named = [NSMutableArray array];
            for (NSDictionary *record in alone) if (alsongScore(record, title, @"") > 0) [named addObject:record];
            done(named);
        });
    });
}

// That waterfall with the catalogue's spelling first, then the one given, credits and glosses off.
static void alsongMatches(SGLyricsRequestContext *context, NSString *title, NSString *artist, NSInteger trackMs,
                          void (^done)(NSArray<NSDictionary *> *)) {
    NSString *asked = SGAlsongSearchTitle(title);
    alsongCatalogName(context, asked, artist, trackMs, ^(NSString *catalogTitle, NSString *catalogArtist) {
        void (^given)(void) = ^{ alsongSpelled(context, asked, artist, done); };
        if (!catalogTitle.length || context.cancelled
            || ([catalogTitle isEqualToString:asked] && [catalogArtist isEqualToString:artist ?: @""])) { given(); return; }
        alsongSpelled(context, catalogTitle, catalogArtist, ^(NSArray *records) {
            if (records.count || context.cancelled) done(records);
            else given();
        });
    });
}

void SGAlsongSheetIn(SGLyricsRequestContext *context, NSString *identifier, void (^done)(SGLyricsResult *)) {
    if (!SGLyricsDecimalID(identifier)) { dispatch_async(dispatch_get_main_queue(), ^{ done(nil); }); return; }
    alsongCall(context, @"GetLyricByID2", @[@[@"lyricID", identifier]], 0, ^id(SGAlsongXML *reader) {
        NSString *lyric = reader.fields[@"lyric"];
        return lyric.length ? SGAlsongResult(lyric) : nil;
    }, ^(SGLyricsResult *result) {
        result.recordID = @(identifier.longLongValue);
        done(result);
    });
}

void SGAlsongSearch(NSString *title, NSString *artist, NSInteger seconds, void (^done)(NSArray<NSDictionary *> *records)) {
    if (!title.length) { dispatch_async(dispatch_get_main_queue(), ^{ done(@[]); }); return; }
    alsongMatches([SGLyricsRequestContext new], title, artist ?: @"", seconds * 1000, ^(NSArray *records) {
        done(records.count > 30 ? [records subarrayWithRange:NSMakeRange(0, 30)] : records);
    });
}

void SGAlsongGetID(NSString *identifier, void (^done)(SGLyricsResult *result)) {
    SGAlsongSheetIn([SGLyricsRequestContext new], identifier, done);
}

// The best few named matches in turn; of those whose sheet fits inside the track, the best named.
static void alsongFetch(SGLyricsRequestContext *context, NSArray<NSDictionary *> *candidates, NSUInteger index, NSInteger trackMs,
                        NSMutableArray<SGLyricsResult *> *sheets, void (^done)(SGLyricsResult *)) {
    if (index >= MIN(candidates.count, kAlsongCandidates) || context.cancelled) {
        // Of the sheets that fit, one with the stacked pronunciation and translation first:
        // that is what anyone turns ALSong on for.
        SGLyricsResult *best = nil, *bare = nil;
        for (SGLyricsResult *sheet in sheets) {
            if (trackMs > 0 && lastStampMs(sheet) > trackMs + kAlsongOverrunMs) continue;
            BOOL stacked = NO;
            for (SGKaraokeLine *line in sheet.karaokeLines) if (line.translation.length || line.pronunciation) { stacked = YES; break; }
            if (stacked) { best = sheet; break; }
            if (!bare) bare = sheet;
        }
        if (!best) best = bare;
        if (!best && sheets.count) {
            best = sheets.firstObject;
            for (SGLyricsResult *sheet in sheets)
                if (labs(lastStampMs(sheet) - trackMs) < labs(lastStampMs(best) - trackMs)) best = sheet;
        }
        done(best);
        return;
    }
    SGAlsongSheetIn(context, candidates[index][@"id"], ^(SGLyricsResult *sheet) {
        if (sheet) [sheets addObject:sheet];
        alsongFetch(context, candidates, index + 1, trackMs, sheets, done);
    });
}

SGLyricsAsk SGAlsongAsk = ^(SGLyricsQuery *query, void (^done)(SGLyricsResult *)) {
    if (!NSThread.isMainThread) { dispatch_async(dispatch_get_main_queue(), ^{ SGAlsongAsk(query, done); }); return; }
    if (!query.title.length) { done(nil); return; }
    SGLyricsRequestContext *context = query.requestContext;
    alsongMatches(context, query.title, query.artist ?: @"", query.seconds * 1000, ^(NSArray *records) {
        if (!records.count) {
            if (!context.failed) context.emptyNameSearch = SGAlsongAsk;
            done(nil);
            return;
        }
        alsongFetch(context, records, 0, query.seconds * 1000, [NSMutableArray array], done);
    });
};
