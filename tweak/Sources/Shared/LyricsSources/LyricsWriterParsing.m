#import "LyricsWriters.h"
#import "LyricsSources.h"

static const NSUInteger kSGMaxWriters = 32, kSGMaxWriterLength = 160, kSGCreditTextLimit = 8192;

static NSString *sgWriterName(id value) {
    if (![value isKindOfClass:NSString.class]) return nil;
    NSString *name = [(NSString *)value stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!name.length || name.length > kSGMaxWriterLength ||
        [name rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound) return nil;
    return name;
}

static void sgAddWriter(NSMutableOrderedSet<NSString *> *names, id value) {
    NSString *name = sgWriterName(value);
    if (name && names.count < kSGMaxWriters) [names addObject:name];
}

static NSArray<NSString *> *sgSplitWriters(NSString *text) {
    if (![text isKindOfClass:NSString.class] || !text.length || text.length > 8192) return @[];
    static NSCharacterSet *separators;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        separators = [NSCharacterSet characterSetWithCharactersInString:@"/、,，;；\r\n"];
    });
    NSMutableOrderedSet<NSString *> *names = [NSMutableOrderedSet orderedSet];
    for (NSString *part in [text componentsSeparatedByCharactersInSet:separators]) sgAddWriter(names, part);
    return names.array;
}

NSArray<NSString *> *SGLyricsWriterNamesExact(id value) {
    NSMutableOrderedSet<NSString *> *names = [NSMutableOrderedSet orderedSet];
    if ([value isKindOfClass:NSArray.class]) {
        for (id item in (NSArray *)value) sgAddWriter(names, item);
    } else sgAddWriter(names, value);
    return names.array;
}

NSArray<NSString *> *SGLyricsWriterNames(id value) {
    NSMutableOrderedSet<NSString *> *names = [NSMutableOrderedSet orderedSet];
    NSArray *items = [value isKindOfClass:NSArray.class] ? (NSArray *)value : @[value ?: NSNull.null];
    for (id item in items) {
        if ([item isKindOfClass:NSString.class]) {
            for (NSString *name in sgSplitWriters(item)) {
                if (names.count >= kSGMaxWriters) break;
                [names addObject:name];
            }
        } else sgAddWriter(names, item);
        if (names.count >= kSGMaxWriters) break;
    }
    return names.array;
}

NSArray<NSString *> *SGLyricsWritersFromMetadata(id metadata) {
    if (![metadata isKindOfClass:NSDictionary.class]) return @[];
    id writers = SGLyricsField(metadata, @"lyricists");
    NSArray<NSString *> *names = [writers isKindOfClass:NSArray.class] ?
        SGLyricsWriterNamesExact(writers) : SGLyricsWriterNames(writers);
    if (!names.count) {
        writers = SGLyricsField(metadata, @"lyricist");
        names = [writers isKindOfClass:NSArray.class] ?
            SGLyricsWriterNamesExact(writers) : SGLyricsWriterNames(writers);
    }
    return names;
}

NSString *SGLyricsWritersJoined(NSArray<NSString *> *names, NSString *language) {
    names = SGLyricsWriterNamesExact(names);
    if (!names.count) return nil;
    if (names.count == 1) return names.firstObject;
    NSString *separator = [language.lowercaseString hasPrefix:@"zh"] ? @"、" : @", ";
    return [names componentsJoinedByString:separator];
}

NSArray<NSString *> *SGLyricsWritersFromLRC(NSString *lrc) {
    if (![lrc isKindOfClass:NSString.class] || !lrc.length || lrc.length > 1024 * 1024) return @[];
    NSMutableOrderedSet<NSString *> *names = [NSMutableOrderedSet orderedSet];
    for (NSString *raw in [lrc componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
        NSString *row = [raw stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if ([row hasPrefix:@"\ufeff"]) row = [row substringFromIndex:1];
        NSUInteger pos = 0;
        // Several ID tags can share one line ("[ti:…][ar:…][lr:…]"), so walk every bracket
        // before the first timestamp/lyric rather than reading only the first tag.
        while (pos < row.length && names.count < kSGMaxWriters) {
            unichar c = [row characterAtIndex:pos];
            if ([NSCharacterSet.whitespaceCharacterSet characterIsMember:c]) { pos++; continue; }
            BOOL fullWidth = c == 0x3010;   // 【
            if (c != '[' && !fullWidth) break;
            NSRange search = NSMakeRange(pos + 1, row.length - pos - 1);
            NSRange close = [row rangeOfString:fullWidth ? @"】" : @"]" options:0 range:search];
            if (close.location == NSNotFound || close.location - pos > 2048) break;
            NSString *tag = [row substringWithRange:NSMakeRange(pos + 1, close.location - pos - 1)];
            NSRange bracketRange = NSMakeRange(pos, NSMaxRange(close) - pos);
            pos = NSMaxRange(close);
            // Metadata tags are only the leading ID brackets. Once a timestamp begins, stop
            // reading this row, so a later bracket cannot be mistaken for another credit tag.
            if ([SGLyricsLRCStamp() firstMatchInString:row options:0 range:bracketRange]) break;
            NSRange colon = [tag rangeOfString:@":"];
            if (colon.location == NSNotFound) colon = [tag rangeOfString:@"："];
            if (colon.location == NSNotFound) continue;
            NSString *key = [[tag substringToIndex:colon.location]
                stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet].lowercaseString;
            // [au:] is the song's author and may be its composer; only [lr:] is the lyricist.
            if (![key isEqual:@"lr"]) continue;
            NSString *value = [tag substringFromIndex:NSMaxRange(colon)];
            for (NSString *name in SGLyricsWriterNames(value)) {
                if (names.count >= kSGMaxWriters) break;
                [names addObject:name];
            }
        }
    }
    if (!names.count) {
        // LRC files can put a timestamp-less credit before the first stamped lyric; linesFromLRC
        // discards that row, so read the raw rows here before anything else loses it. Only the
        // leading untimed rows can name a lyricist (a stamped lyric would stop the row parser);
        // keep the conversion to those rows so a long LRC does not allocate every line.
        NSArray<NSString *> *rows = [lrc componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet];
        NSMutableArray<NSString *> *leading = [NSMutableArray array];
        NSRegularExpression *stamp = SGLyricsLRCStamp();
        for (NSString *raw in rows) {
            NSString *row = [raw stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
            if ([row hasPrefix:@"\ufeff"]) row = [row substringFromIndex:1];
            if ([stamp firstMatchInString:row options:0 range:NSMakeRange(0, row.length)]) break;
            [leading addObject:raw];
        }
        return SGLyricsWritersFromLines(SGKaraokeStaticLines(leading));
    }
    return names.array;
}

static NSRegularExpression *sgCreditRows(void) {
    static NSRegularExpression *rows;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        rows = [NSRegularExpression regularExpressionWithPattern:
            @"^\\s*(?:lyrics(?:\\s+by)?|lyricists?|words\\s+by|(?:words|lyrics)\\s*(?:and|&)\\s*music(?:\\s+by)?|music\\s*(?:and|&)\\s*(?:lyrics|words)(?:\\s+by)?|作词作曲|作詞作曲|词曲作者|詞曲作者|词曲|詞曲|作词人|作詞人|词作者|詞作者|填词人|填詞人|填词|填詞|词作家|詞作家|作词家|作詞家|作词者|作詞者|作词|作詞|詞|词|작사)\\s*[:：]\\s*(.+)$"
            options:NSRegularExpressionCaseInsensitive error:nil];
    });
    return rows;
}

static NSRegularExpression *sgOtherCreditRows(void) {
    static NSRegularExpression *rows;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        rows = [NSRegularExpression regularExpressionWithPattern:
            @"^\\s*(?:written\\s+by|composers?|composed\\s+by|music(?:\\s+by)?|producers?|produced\\s+by|arrangers?|arranged\\s+by|vocalists?|vocals?|演唱者?|作曲|編曲|编曲|작곡|편곡)\\s*[:：]"
            options:NSRegularExpressionCaseInsensitive error:nil];
    });
    return rows;
}

static NSRegularExpression *sgCreditBreak(void) {
    static NSRegularExpression *breakRow;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // "作词: A 作曲: B" is one credit row on some Chinese lyric sheets; the lyricist ends
        // where the next role label begins.
        breakRow = [NSRegularExpression regularExpressionWithPattern:
            @"[\\s/／（(,，、;；]++(?:作曲|編曲|编曲|作詞作曲|作词作曲|詞曲作者|词曲作者|詞曲|词曲|作詞人|作词人|词作者|詞作者|填词人|填詞人|填词|填詞|词作家|詞作家|作詞家|作词家|作詞者|作词者|作詞|作词|詞|词|lyrics?\\s*(?:by)?|lyricists?|words\\s+by|(?:words|lyrics)\\s*(?:and|&)\\s*music(?:\\s+by)?|music\\s*(?:and|&)\\s*(?:lyrics|words)(?:\\s+by)?|music(?:\\s+by)?|written\\s+by|composers?|composed\\s+by|producers?|produced\\s+by|arrangers?|arranged\\s+by|vocalists?|vocals?|演唱者?|작사|작곡|편곡)\\s*[:：]"
            options:NSRegularExpressionCaseInsensitive error:nil];
    });
    return breakRow;
}

static NSRegularExpression *sgLyricistLabels(void) {
    static NSRegularExpression *labels;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // The label can occur more than once in one row ("作词: Alice / 作词: Bob").
        labels = [NSRegularExpression regularExpressionWithPattern:
            @"(?:^|[\\s/／（(,，、;；])(?:lyrics(?:\\s+by)?|lyricists?|words\\s+by|(?:words|lyrics)\\s*(?:and|&)\\s*music(?:\\s+by)?|music\\s*(?:and|&)\\s*(?:lyrics|words)(?:\\s+by)?|作词作曲|作詞作曲|词曲作者|詞曲作者|词曲|詞曲|作词人|作詞人|词作者|詞作者|填词人|填詞人|填词|填詞|词作家|詞作家|作词家|作詞家|作词者|作詞者|作词|作詞|詞|词|작사)\\s*[:：]"
            options:NSRegularExpressionCaseInsensitive error:nil];
    });
    return labels;
}

static void sgAddLyricistsInRow(NSMutableOrderedSet<NSString *> *names, NSString *text) {
    if (text.length > kSGCreditTextLimit) text = [text substringToIndex:kSGCreditTextLimit];
    for (NSTextCheckingResult *label in [sgLyricistLabels() matchesInString:text options:0 range:NSMakeRange(0, text.length)]) {
        if (names.count >= kSGMaxWriters) break;
        NSString *value = [text substringFromIndex:NSMaxRange(label.range)];
        NSRange next = [sgCreditBreak() rangeOfFirstMatchInString:value options:0 range:NSMakeRange(0, value.length)];
        if (next.location != NSNotFound) value = [value substringToIndex:next.location];
        value = [value stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        // A role boundary can consume an opening parenthesis ("…（作词: Bob）"). Its matching
        // closing parenthesis belongs to the role separator, not to the name; keep parentheses
        // that are actually part of the name itself.
        NSString *labelText = [text substringWithRange:label.range];
        NSRange asciiOpen = [labelText rangeOfString:@"(" options:NSBackwardsSearch];
        NSRange wideOpen = [labelText rangeOfString:@"（" options:NSBackwardsSearch];
        BOOL wide = wideOpen.location != NSNotFound && (asciiOpen.location == NSNotFound || wideOpen.location > asciiOpen.location);
        BOOL ascii = !wide && asciiOpen.location != NSNotFound;
        if (wide && [value hasSuffix:@"）"]) value = [value substringToIndex:value.length - 1];
        else if (ascii && [value hasSuffix:@")"]) value = [value substringToIndex:value.length - 1];
        for (NSString *name in SGLyricsWriterNames(value)) {
            if (names.count >= kSGMaxWriters) break;
            [names addObject:name];
        }
    }
}

NSArray<NSString *> *SGLyricsWritersFromLines(NSArray *lines) {
    if (![lines isKindOfClass:NSArray.class] || !lines.count) return @[];
    NSMutableOrderedSet<NSString *> *names = [NSMutableOrderedSet orderedSet];
    NSUInteger scanned = 0;
    for (id item in lines) {
        if (++scanned > 24 || names.count >= kSGMaxWriters) break;
        if (![item isKindOfClass:SGKaraokeLine.class]) continue;
        NSString *text = SGKaraokeLineText((SGKaraokeLine *)item);
        text = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (!text.length) continue;
        // A credit row can be wrapped in brackets by some LRC producers.
        if ((text.length > 2) && (([text hasPrefix:@"["] && [text hasSuffix:@"]"]) || ([text hasPrefix:@"【"] && [text hasSuffix:@"】"]))) {
            NSString *inner = [[text substringWithRange:NSMakeRange(1, text.length - 2)]
                stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
            // Identifier tags ([ar:Singer], [length:…], [offset:…]) are not lyric rows. Do not
            // stop before a later credit row, but keep a bracketed lyricist credit.
            NSRange innerRange = NSMakeRange(0, inner.length);
            BOOL credit = [sgCreditRows() firstMatchInString:inner options:0 range:innerRange] != nil ||
                [sgOtherCreditRows() firstMatchInString:inner options:0 range:innerRange] != nil;
            if (!credit && [inner rangeOfString:@"^\\s*[A-Za-z][A-Za-z0-9_-]*\\s*[:：]" options:NSRegularExpressionSearch].location != NSNotFound)
                continue;
            text = inner;
        }
        BOOL lyricRow = [sgCreditRows() firstMatchInString:text options:0 range:NSMakeRange(0, text.length)] != nil;
        BOOL otherRow = !lyricRow &&
            [sgOtherCreditRows() firstMatchInString:text options:0 range:NSMakeRange(0, text.length)] != nil;
        if (lyricRow || otherRow) {
            // A composer or producer row may come before the lyricist row: skip its value but
            // keep walking to every lyricist label in the same row.
            sgAddLyricistsInRow(names, text);
            continue;
        }
        if ([text rangeOfCharacterFromSet:NSCharacterSet.letterCharacterSet].location != NSNotFound) break;
    }
    return names.array;
}

static NSString *sgRoleKey(id value) {
    if (![value isKindOfClass:NSString.class]) return nil;
    NSString *text = [(NSString *)value lowercaseString];
    NSMutableString *key = [NSMutableString stringWithCapacity:text.length];
    for (NSUInteger i = 0; i < text.length; i++) {
        unichar c = [text characterAtIndex:i];
        if ([NSCharacterSet.letterCharacterSet characterIsMember:c]) [key appendFormat:@"%C", c];
    }
    return key;
}

static BOOL sgNamesLyricist(NSString *value) {
    NSString *key = sgRoleKey(value);
    if (!key.length) return NO;
    return [key rangeOfString:@"lyric"].location != NSNotFound ||
        [key rangeOfString:@"作词"].location != NSNotFound ||
        [key rangeOfString:@"作詞"].location != NSNotFound ||
        [key rangeOfString:@"填词"].location != NSNotFound ||
        [key rangeOfString:@"填詞"].location != NSNotFound ||
        [key rangeOfString:@"词作"].location != NSNotFound ||
        [key rangeOfString:@"詞作"].location != NSNotFound ||
        [key rangeOfString:@"词曲"].location != NSNotFound ||
        [key rangeOfString:@"詞曲"].location != NSNotFound ||
        [key rangeOfString:@"작사"].location != NSNotFound;
}

NSArray<NSString *> *SGLyricsWritersFromSpotifyCredits(id root) {
    NSMutableOrderedSet<NSString *> *names = [NSMutableOrderedSet orderedSet];
    id candidates[] = {root, [root isKindOfClass:NSDictionary.class] ? root[@"credits"] : nil,
        [root isKindOfClass:NSDictionary.class] ? root[@"trackCredits"] : nil,
        [root isKindOfClass:NSDictionary.class] ? root[@"body"] : nil};
    for (NSUInteger i = 0; i < sizeof(candidates) / sizeof(*candidates); i++) {
        id container = candidates[i];
        if (![container isKindOfClass:NSDictionary.class]) continue;
        NSArray *roles = [container[@"roleCredits"] isKindOfClass:NSArray.class] ? container[@"roleCredits"] : nil;
        if (!roles) continue;
        for (id rawRole in roles) {
            NSDictionary *role = [rawRole isKindOfClass:NSDictionary.class] ? rawRole : nil;
            if (![role isKindOfClass:NSDictionary.class]) continue;
            // Spotify groups writers under a broad "Writers" role and puts the fine-grained
            // "composer" / "lyricist" role on each artist's subroles. The Spotify UI shows that
            // subrole, so a person can read "Lyricist" there while the group title is only
            // "Writers". Fall back to roleTitle only when subroles do not decide the artist.
            BOOL roleIsLyricist = sgNamesLyricist(role[@"roleTitle"]);
            id artists = role[@"artists"];
            for (id artist in [artists isKindOfClass:NSArray.class] ? (NSArray *)artists : @[]) {
                BOOL writer = roleIsLyricist;
                if ([artist isKindOfClass:NSDictionary.class]) {
                    id subroles = artist[@"subroles"];
                    NSArray *roles = [subroles isKindOfClass:NSArray.class] ? (NSArray *)subroles : nil;
                    if (roles.count) {
                        // Explicit fine-grained roles decide even when the group title says
                        // "Lyricists": a composer in that group is still only a composer.
                        writer = NO;
                        for (id subrole in roles) {
                            if (sgNamesLyricist(subrole)) { writer = YES; break; }
                        }
                    }
                }
                if (!writer) continue;
                id name = [artist isKindOfClass:NSDictionary.class] ? (artist[@"name"] ?: artist[@"displayName"]) : artist;
                sgAddWriter(names, name);
                if (names.count >= kSGMaxWriters) break;
            }
        }
        if (names.count) break;   // the first shape that carried credits is the answer
    }
    return names.array;
}
