#!/usr/bin/env python3
"""Turns a TTML document into a fixture: every timing, voice, backing span, translation and
transliteration kept where it is, every word swapped for filler of the same script and length, and
the credited songwriters and lyricists dropped, so the harness plays a song's shape without carrying its lyrics.

    ./anonymise.py song.ttml > fixture.ttml
"""
import re
import sys

LATIN = "loremipsumdolorsitametconsecteturadipiscingelitseddoeiusmodtemporincididunt"
KANA = "あいうえおかきくけこさしすせそたちつてとなにぬねのはひふへほまみむめもやゆよらりるれろわ"
HANGUL = "가나다라마바사아자차카타파하거너더러머버서어저처"
HAN = "一二三四五六七八九十百千万天地山川花風月"
HEBREW_ARABIC = "אבגדהוזחטיכלמנסעפצקרשת"

def swap(ch, i):
    code = ord(ch)
    if ch.isascii() and ch.isalpha():
        c = LATIN[i % len(LATIN)]
        return c.upper() if ch.isupper() else c
    if 0x3040 <= code < 0x3100:
        return KANA[i % len(KANA)]
    if 0xAC00 <= code < 0xD7A4:
        return HANGUL[i % len(HANGUL)]
    if 0x3400 <= code < 0xA000:
        return HAN[i % len(HAN)]
    if 0x0590 <= code < 0x0900:
        return HEBREW_ARABIC[i % len(HEBREW_ARABIC)]
    if ch.isalpha():
        return LATIN[i % len(LATIN)]
    return ch

def filler(text):
    """Each run of letters is swapped as a whole, seeded by the run itself, so a word reads the same
    filler wherever it comes: a pronunciation that spells a line out as itself still does."""
    def run(match):
        word = match.group(0)
        seed = sum(ord(c) * (k + 7) for k, c in enumerate(word.lower()))
        return "".join(swap(c, seed + k) for k, c in enumerate(word))
    return re.sub(r"[^\W\d_]+", run, text)

def main(path):
    xml = open(path, encoding="utf-8").read()
    prefix = r"(?:[A-Za-z_][\w.-]*:)?"
    # Containers may be namespaced and carry attributes (e.g. amll:lyricists xmlns:amll="...").
    for name in ("songwriters", "lyricists"):
        # Remove self-closing credit elements first so their following markup (e.g. a translation)
        # can never be consumed as the body of a paired element.
        xml = re.sub(rf"<{prefix}{name}\b[^>]*/\s*>", "", xml, flags=re.S | re.I)
        xml = re.sub(rf"<{prefix}{name}\b[^>]*>.*?</{prefix}{name}\s*>", "", xml, flags=re.S | re.I)
    keys = r"(?:songwriter|songwriters|lyricist|lyricists)"
    # Namespaced metadata (amll:meta), both quote styles, and paired as well as self-closing
    # elements all carry the same credit and must not survive anonymisation.
    xml = re.sub(
        rf'<(?:[A-Za-z_][\w.-]*:)?meta\b[^>]*?\bkey\s*=\s*(?:"{keys}"|\'{keys}\')[^>]*?(?:/\s*>|>.*?</(?:[A-Za-z_][\w.-]*:)?meta\s*>)',
        "", xml, flags=re.S | re.I)
    # Text between tags (including CDATA) only: the tags and their attributes stay as they were.
    xml = re.sub(r"<!\[CDATA\[(.*?)\]\]>|>([^<]+)<",
                 lambda m: "<![CDATA[" + filler(m.group(1)) + "]]>" if m.group(1) is not None
                 else ">" + filler(m.group(2)) + "<", xml, flags=re.S)
    sys.stdout.write(xml)

if __name__ == "__main__":
    main(sys.argv[1])
