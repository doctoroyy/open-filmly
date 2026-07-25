import 'package:flutter_test/flutter_test.dart';
import 'package:open_filmly/data/models/media.dart';
import 'package:open_filmly/services/intelligence/media_naming_service.dart';

void main() {
  const service = MediaNamingService();

  Media movie({
    required String id,
    required String title,
    required String year,
    required String path,
    String? detailsJson,
  }) {
    return Media(
      id: id,
      title: title,
      year: year,
      type: MediaType.movie,
      path: path,
      fullPath: path,
      detailsJson: detailsJson,
    );
  }

  test('proposes Title (Year) for movies with identity', () {
    final proposal = service.propose(
      movie(
        id: 'm1',
        title: 'WALL-E',
        year: '2008',
        path: r'/Movies/WALL.E.2008.1080p.BluRay.x264.mkv',
        detailsJson: '{"tmdbId":10681}',
      ),
    );

    expect(proposal.blocked, isFalse);
    expect(proposal.needsRename, isTrue);
    expect(proposal.proposedName, 'WALL-E (2008).mkv');
    expect(proposal.ruleId, 'movie.title_year');
    expect(proposal.evidence, contains('1080p'));
  });

  test('blocks movie rename without metadata identity', () {
    final proposal = service.propose(
      movie(
        id: 'm2',
        title: 'Random Clip',
        year: '',
        path: r'/Clips/random_clip.mp4',
      ),
    );

    expect(proposal.blocked, isTrue);
    expect(proposal.blockReason, 'missingIdentity');
    expect(proposal.proposedName, isEmpty);
  });

  test('proposes Show - SxxEyy for TV with episode token', () {
    final proposal = service.propose(
      Media(
        id: 't1',
        title: '怪奇物语',
        year: '2016',
        type: MediaType.tv,
        path: r'/TV/Stranger.Things.S01E01.1080p.mkv',
        fullPath: r'/TV/Stranger.Things.S01E01.1080p.mkv',
        detailsJson: '{"tmdbId":66732}',
      ),
    );

    expect(proposal.blocked, isFalse);
    expect(proposal.proposedName, '怪奇物语 - S01E01.mkv');
    expect(proposal.ruleId, 'tv.show_sxxexx');
  });

  test('scan marks target-name collisions', () {
    final a = movie(
      id: 'a',
      title: 'Same Title',
      year: '1999',
      path: r'/A/Same.Title.1999.REMUX.mkv',
      detailsJson: '{"tmdbId":1}',
    );
    final b = movie(
      id: 'b',
      title: 'Same Title',
      year: '1999',
      path: r'/B/Same.Title.1999.WEBRip.mkv',
      detailsJson: '{"tmdbId":1}',
    );

    final results = service.scan([a, b]);
    expect(results, hasLength(2));
    expect(results.every((item) => item.collisionRisk), isTrue);
  });

  test('fingerprint is stable for the same proposal snapshot', () {
    final item = movie(
      id: 'm1',
      title: 'WALL-E',
      year: '2008',
      path: r'/Movies/WALL.E.2008.1080p.mkv',
      detailsJson: '{"tmdbId":10681}',
    );
    final proposal = service.propose(item);
    final a = service.fingerprint(item, proposal);
    final b = service.fingerprint(item, proposal);
    expect(a, b);
    expect(a, contains('m1'));
  });
}
