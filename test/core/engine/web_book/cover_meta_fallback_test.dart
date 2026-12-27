import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/engine/web_book/cover_meta_fallback.dart';

void main() {
  const base = 'https://book.example/detail/1';

  test('extracts og:image and resolves relative urls', () {
    expect(
      extractCoverUrlFromHtml(
        '<meta content="/img/cover.jpg?x=1&amp;y=2" property="og:image">',
        base,
      ),
      'https://book.example/img/cover.jpg?x=1&y=2',
    );
    expect(
      extractCoverUrlFromHtml(
        '<meta name="twitter:image" content="//cdn.example/c.png">',
        base,
      ),
      'https://cdn.example/c.png',
    );
  });

  test('falls back to image_src and cover-like img tags', () {
    expect(
      extractCoverUrlFromHtml(
        '<link rel="image_src" href="https://cdn.example/a.jpg">',
        base,
      ),
      'https://cdn.example/a.jpg',
    );
    expect(
      extractCoverUrlFromHtml(
        '<img data-src="https://cdn.example/b.webp" class="book-cover">',
        base,
      ),
      'https://cdn.example/b.webp',
    );
  });

  test('ignores unrelated images and data urls', () {
    expect(
      extractCoverUrlFromHtml(
        '<img src="https://cdn.example/logo.png" alt="網站標誌">'
        '<meta property="og:image" content="data:image/png;base64,abc">',
        base,
      ),
      isNull,
    );
    expect(extractCoverUrlFromHtml('<div>沒有封面</div>', base), isNull);
    expect(extractCoverUrlFromHtml(null, base), isNull);
  });
}
