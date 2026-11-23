import 'package:cupertino_native_better/cupertino_native_better.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../data/models/library_shelf.dart';
import '../../data/models/media.dart';
import '../../data/models/resource_source.dart';
import '../../features/config/ai_provider_settings_page.dart';
import '../../features/config/config_page.dart';
import '../../features/config/emby_browser_page.dart';
import '../../features/config/smb_browser_page.dart';
import '../../features/config/webdav_browser_page.dart';
import '../../features/home/home_page.dart';
import '../../features/home/me_page.dart';
import '../../features/home/search_page.dart';
import '../../features/intelligence/media_agent_page.dart';
import '../../features/library/favorites_page.dart';
import '../../features/library/library_page.dart';
import '../../features/library/media_detail_page.dart';
import '../../features/library/recent_page.dart';
import '../../features/player/player_page.dart';
import '../../features/purchase/ai_pro_paywall.dart';
import '../../features/shell/app_shell.dart';
import '../../features/sources/local_folders_page.dart';
import '../../features/sources/resource_source_pages.dart';
import '../../features/sources/sources_page.dart';
import '../../services/purchase/pro_entitlement_service.dart';
import '../../widgets/filmly_design.dart';

/// Location for a media detail page. Ids are raw file paths / URIs, so they
/// must be query-encoded — never interpolate an id into the path.
String mediaDetailLocation(String mediaId) =>
    '/media?id=${Uri.encodeQueryComponent(mediaId)}';

/// 生成指向 Filmly Agent 的路由地址，支持附带初始提示词或斜杠指令。
String agentLocation({String? prompt}) {
  final trimmed = prompt?.trim();
  if (trimmed == null || trimmed.isEmpty) return '/agent';
  return '/agent?prompt=${Uri.encodeQueryComponent(trimmed)}';
}

/// Wraps [child] in a soft fade + subtle upward slide transition, shared by
/// all in-shell routes so the content area cross-fades between pages.
CustomTransitionPage<void> _fadePage(GoRouterState state, Widget child) {
  return CustomTransitionPage<void>(
    key: state.pageKey,
    transitionDuration: const Duration(milliseconds: 240),
    reverseTransitionDuration: const Duration(milliseconds: 160),
    transitionsBuilder: (context, animation, secondaryAnimation, child) {
      final curved = CurvedAnimation(
        parent: animation,
        curve: Curves.easeOutCubic,
      );
      return FadeTransition(
        opacity: curved,
        child: SlideTransition(
          position: Tween<Offset>(
            begin: const Offset(0, 0.02),
            end: Offset.zero,
          ).animate(curved),
          child: child,
        ),
      );
    },
    child: child,
  );
}

Page<void> _tabPage(GoRouterState state, Widget child) {
  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS) {
    return NoTransitionPage<void>(key: state.pageKey, child: child);
  }
  return _fadePage(state, child);
}

/// 二级推送页面：iOS 使用原生 CupertinoPage 支持侧滑返回，其余平台柔和淡入。
Page<void> _pushPage(GoRouterState state, Widget child) {
  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS) {
    return CupertinoPage<void>(key: state.pageKey, child: child);
  }
  return _fadePage(state, child);
}

/// Builds the application router. The [initialLocation] override is kept
/// injectable so widget tests can boot directly into a specific route.
GoRouter createAppRouter({String initialLocation = '/'}) {
  final rootNavigatorKey = GlobalKey<NavigatorState>();
  final shellNavigatorKey = GlobalKey<NavigatorState>();
  return GoRouter(
    navigatorKey: rootNavigatorKey,
    observers: [CNTabBarRouteObserver()],
    initialLocation: initialLocation,
    routes: [
      GoRoute(
        parentNavigatorKey: rootNavigatorKey,
        path: '/player',
        builder: (context, state) {
          final args = state.extra as PlayerArgs;
          return PlayerPage(args: args);
        },
      ),
      ShellRoute(
        navigatorKey: shellNavigatorKey,
        builder: (context, state, child) => AppShell(child: child),
      routes: [
        GoRoute(
          path: '/',
          pageBuilder: (context, state) => _tabPage(state, const HomePage()),
        ),
        GoRoute(
          path: '/search',
          pageBuilder: (context, state) => _tabPage(state, const SearchPage()),
        ),
        GoRoute(
          path: '/ask',
          redirect: (context, state) {
            final q = state.uri.queryParameters['q']?.trim();
            return agentLocation(
              prompt: q != null && q.isNotEmpty ? '/find $q' : '/find',
            );
          },
        ),
        GoRoute(
          path: '/ask-filmly',
          redirect: (context, state) {
            final q = state.uri.queryParameters['q']?.trim();
            return agentLocation(
              prompt: q != null && q.isNotEmpty ? '/find $q' : '/find',
            );
          },
        ),
        GoRoute(
          path: '/me',
          pageBuilder: (context, state) => _tabPage(state, const MePage()),
        ),
        GoRoute(
          path: '/recent',
          pageBuilder: (context, state) => _pushPage(state, const RecentPage()),
        ),
        GoRoute(
          path: '/movies',
          pageBuilder: (context, state) =>
              _pushPage(state, const LibraryPage(shelf: LibraryShelf.movie)),
        ),
        GoRoute(
          path: '/tv',
          pageBuilder: (context, state) =>
              _pushPage(state, const LibraryPage(shelf: LibraryShelf.tv)),
        ),
        GoRoute(
          path: '/favorites',
          pageBuilder: (context, state) =>
              _pushPage(state, const FavoritesPage()),
        ),
        GoRoute(
          path: '/anime',
          pageBuilder: (context, state) =>
              _pushPage(state, const LibraryPage(shelf: LibraryShelf.anime)),
        ),
        GoRoute(
          path: '/variety',
          pageBuilder: (context, state) =>
              _pushPage(state, const LibraryPage(shelf: LibraryShelf.variety)),
        ),
        GoRoute(
          path: '/concert',
          pageBuilder: (context, state) =>
              _pushPage(state, const LibraryPage(shelf: LibraryShelf.concert)),
        ),
        GoRoute(
          path: '/documentary',
          pageBuilder: (context, state) => _pushPage(
            state,
            const LibraryPage(shelf: LibraryShelf.documentary),
          ),
        ),
        GoRoute(
          path: '/other',
          pageBuilder: (context, state) =>
              _pushPage(state, const LibraryPage(shelf: LibraryShelf.other)),
        ),
        GoRoute(
          path: '/unmatched',
          pageBuilder: (context, state) =>
              _pushPage(state, const LibraryPage(type: MediaType.unknown)),
        ),
        GoRoute(
          // Media ids are raw file paths / URIs (slashes, spaces, CJK), so
          // they travel as a query parameter — a path segment would break
          // route matching (GoException: no routes for location).
          path: '/media',
          pageBuilder: (context, state) {
            final id = state.uri.queryParameters['id'] ?? '';
            final heroTag = state.extra is String
                ? state.extra as String
                : state.uri.queryParameters['hero'];
            return _pushPage(state, MediaDetailPage(id: id, heroTag: heroTag));
          },
        ),
        GoRoute(
          path: '/sources',
          pageBuilder: (context, state) =>
              _tabPage(state, const SourcesPage()),
        ),
        GoRoute(
          path: '/sources/local',
          pageBuilder: (context, state) =>
              _pushPage(state, const LocalFoldersPage()),
        ),
        GoRoute(
          path: '/sources/add',
          pageBuilder: (context, state) =>
              _pushPage(state, const AddResourceSourcePage()),
        ),
        GoRoute(
          path: '/sources/edit',
          pageBuilder: (context, state) {
            final typeName = state.uri.queryParameters['type'] ?? 'webdav';
            final type = ResourceSourceType.values.firstWhere(
              (value) => value.name == typeName,
              orElse: () => ResourceSourceType.webdav,
            );
            return _pushPage(
              state,
              ResourceSourceEditorPage(
                type: type,
                sourceId: state.uri.queryParameters['sourceId'],
              ),
            );
          },
        ),
        GoRoute(
          path: '/smb',
          pageBuilder: (context, state) => _pushPage(
            state,
            SmbBrowserPage(sourceId: state.uri.queryParameters['sourceId']),
          ),
        ),
        GoRoute(
          path: '/webdav',
          pageBuilder: (context, state) => _pushPage(
            state,
            WebDavBrowserPage(sourceId: state.uri.queryParameters['sourceId']),
          ),
        ),
        GoRoute(
          path: '/emby',
          pageBuilder: (context, state) => _pushPage(
            state,
            EmbyBrowserPage(sourceId: state.uri.queryParameters['sourceId']),
          ),
        ),
        GoRoute(
          path: '/config',
          pageBuilder: (context, state) => _pushPage(state, const ConfigPage()),
        ),
        GoRoute(
          path: '/config/ai',
          pageBuilder: (context, state) => _pushPage(
            state,
            AiProviderSettingsPage(
              initialProviderId: state.uri.queryParameters['provider'],
            ),
          ),
        ),
        GoRoute(
          path: '/memory',
          redirect: (_, _) => agentLocation(prompt: '/memory'),
        ),
        GoRoute(
          path: '/personal-memory',
          redirect: (_, _) => agentLocation(prompt: '/memory'),
        ),
        GoRoute(
          path: '/intelligence',
          redirect: (_, _) => agentLocation(prompt: '/audit'),
        ),
        GoRoute(
          path: '/collections',
          redirect: (_, _) => agentLocation(prompt: '查看我的智能合集'),
        ),
        GoRoute(
          path: '/smart-collections',
          redirect: (_, _) => agentLocation(prompt: '查看我的智能合集'),
        ),
        GoRoute(
          path: '/agent',
          pageBuilder: (context, state) => _pushPage(
            state,
            _AiProRouteGuard(
              child: MediaAgentPage(
                initialPrompt: state.uri.queryParameters['prompt'],
              ),
            ),
          ),
        ),
        GoRoute(
          path: '/agent/:conversationId',
          pageBuilder: (context, state) => _pushPage(
            state,
            _AiProRouteGuard(
              child: MediaAgentPage(
                conversationId: state.pathParameters['conversationId'],
              ),
            ),
          ),
        ),
      ],
    ),
  ],
  );
}

/// AI 路由守卫：未解锁 AI Pro 时展示整页买断门控视图，解锁后立即呈现目标页面。
class _AiProRouteGuard extends ConsumerWidget {
  const _AiProRouteGuard({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final entitlement = ref.watch(proEntitlementProvider);
    if (entitlement.isUnlocked) {
      return child;
    }
    if (entitlement.status == ProEntitlementStatus.loading) {
      return const Scaffold(
        backgroundColor: FilmlyPalette.background,
        body: Center(child: FilmlyLoadingIndicator()),
      );
    }
    return const AiProGateView();
  }
}

final appRouter = createAppRouter();
