import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:crypto/crypto.dart';
import 'package:easy_localization/easy_localization.dart';
import 'image_compression_service.dart';

class SupabaseService {
  static const String supabaseUrl = 'https://dxdkitnroypbblazblja.supabase.co';
  static const String supabaseAnonKey = 'sb_publishable_gL8ImGd6TS-gdPOr92leHQ_Cwjiw25Y';

  /// Web Client ID from Google Cloud Console (OAuth 2.0 Client IDs -> Web application)
  /// Used for Native Google Sign-In with Supabase (signInWithIdToken).
  static const String webClientId = '713301178464-t3qotjr5fice17jfgbm0av73o0c0im3c.apps.googleusercontent.com';

  static final SupabaseClient _fallbackClient = SupabaseClient(supabaseUrl, supabaseAnonKey);

  static SupabaseClient get client {
    try {
      return Supabase.instance.client;
    } catch (_) {
      return _fallbackClient;
    }
  }
  static SupabaseClient get _supabase => client;

  static String toUuid(String id) {
    final clean = id.trim();
    if (clean.isEmpty) return '00000000-0000-0000-0000-000000000000';
    final uuidRegex = RegExp(r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$');
    if (uuidRegex.hasMatch(clean)) return clean.toLowerCase();
    final bytes = md5.convert(utf8.encode(clean)).bytes;
    final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20, 32)}';
  }

  static Future<void> init() async {
    try {
      await Supabase.initialize(
        url: supabaseUrl,
        anonKey: supabaseAnonKey,
        authOptions: const FlutterAuthClientOptions(
          authFlowType: AuthFlowType.pkce,
        ),
      );
      // Restore legacy REST-auth session into Supabase Auth client if needed
      if (client.auth.currentUser == null) {
        try {
          final prefs = await SharedPreferences.getInstance();
          final savedRefresh = prefs.getString('supabase_refresh_token');
          if (savedRefresh != null && savedRefresh.trim().isNotEmpty) {
            await client.auth.setSession(savedRefresh.trim());
          }
        } catch (e) {
          debugPrint('Supabase legacy session restore skipped: $e');
        }
      }
    } catch (e) {
      debugPrint('Supabase initialize warning: $e');
    }
  }

  static const String bucketAvatars = 'avatars';
  static const String bucketCovers = 'covers';
  static const String bucketPosts = 'posts';
  static const String bucketTeamLogos = 'team-logos';
  static const String bucketScreenshots = 'screenshots';
  static const String bucketUploads = 'posts';
  static const String bucketMatchProofs = 'screenshots';

  static String? lastBanError;

  static Map<String, String> get _headers {
    String token = supabaseAnonKey;
    try {
      final accessToken = client.auth.currentSession?.accessToken;
      if (accessToken != null && accessToken.trim().isNotEmpty) {
        token = accessToken.trim();
      }
    } catch (_) {}
    return {
      'apikey': supabaseAnonKey,
      'Authorization': 'Bearer $token',
    };
  }

  // ============================================================
  // STEAM & ALL 14 APP GAMES NEWS METHODS (30-MINUTE AUTO CYCLE)
  // ============================================================
  static List<Map<String, dynamic>> _cachedMergedNews = [];
  static DateTime? _lastNewsMemoryFetch;
  static bool _isSyncing14Games = false;
  static DateTime? _last14GamesSyncTime;

  /// All 14 games present in GamesScreen
  static const List<Map<String, String>> all14AppGamesSpecs = [
    {
      'gameName': 'Free Fire',
      'category': 'Battle Royale',
      'imageUrl': 'https://cdn.wildflamestudio.com/common/web_event/official2.ff.garena.all/20269/53c120cc950c9ead6beb2f5f6d8aadff.jpg',
      'rssQuery': '%22Free+Fire%22+Garena+update+OR+event+OR+OB',
      'defaultTitleEn': 'Garena Free Fire Latest OB Update: New Character Abilities, Weapon Balance & Booyah Pass Rewards',
      'defaultTitleUr': 'گرینا فری فائر نئی OB اپ ڈیٹ: نئے کریکٹر ایبیلیٹیز، ویپن بیلنس اور بویاہ پاس ریوارڈز جاری',
      'defaultDescEn':
          'Garena Free Fire has rolled out its latest seasonal patch and Booyah Pass updates for Battle Royale and Clash Squad players. The update introduces tactical weapon balance adjustments, character skill cooldown refinements, and anti-cheat enhancements across ranked servers.\n\nPlayers participating in daily Free Fire custom rooms, squad matches, and weekly team leaderboards can unlock new seasonal bundles, weapon skins, and event rewards during this 30-minute live update cycle.',
      'defaultDescUr':
          'گرینا فری فائر نے بیٹل رائل اور کلیش اسکواڈ کھلاڑیوں کے لیے اپنی تازہ ترین سیزنل پیچ اور بویاہ پاس اپ ڈیٹس جاری کر دی ہیں۔ اس اپ ڈیٹ میں ویپن بیلنس، کریکٹر اسکلز اور رینکڈ سرورز کے لیے نئے فیچرز شامل کیے گئے ہیں۔',
    },
    {
      'gameName': 'PUBG Mobile',
      'category': 'Battle Royale',
      'imageUrl': 'https://cdn.akamai.steamstatic.com/steam/apps/578080/header.jpg',
      'rssQuery': '%22PUBG+Mobile%22+OR+BGMI+update+OR+Royale+Pass+OR+esports',
      'defaultTitleEn': 'PUBG Mobile Latest Season & Royale Pass Update: New Themed Mode, Erangel Changes & Esports News',
      'defaultTitleUr': 'پب جی موبائل نئے سیزن اور رائل پاس کی اپ ڈیٹ: نیا تھیمڈ موڈ، ارینگل تبدیلیاں اور ای اسپورٹس خبریں',
      'defaultDescEn':
          'PUBG Mobile continues to expand its competitive Battle Royale experience with new themed gameplay mechanics, vehicle handling improvements, and Royale Pass mythic rewards. Squads dropping into Erangel, Livik, and Miramar will notice smoother frame stability and updated loot distribution in high-tier zones.\n\nCompetitive teams and tournament contenders can now test the latest weapon recoil tuning and seasonal ranked milestones.',
      'defaultDescUr':
          'پب جی موبائل نے نئے تھیمڈ موڈ، گاڑیوں کے بہتر کنٹرول اور رائل پاس کے نئے انعامات کے ساتھ اپنی تازہ ترین اپ ڈیٹ جاری کر دی ہے۔ ارینگل، لیوک اور میرامار میں اسکواڈز کو مزیدبہتر فریم ریٹ اور نیا لوٹ سسٹم ملے گا۔',
    },
    {
      'gameName': 'Call Of Duty',
      'category': 'FPS / Shooting',
      'imageUrl': 'https://i.pinimg.com/736x/2c/68/00/2c68004e2013ffe544dd18688a4527d5.jpg',
      'rssQuery': '%22Call+of+Duty+Mobile%22+OR+%22Call+of+Duty%22+season+update',
      'defaultTitleEn': 'Call of Duty Mobile & Warzone New Season Update: Multiplayer Maps, Loadout Meta & Ranked Rewards',
      'defaultTitleUr': 'کال آف ڈیوٹی موبائل اور وارزون نیا سیزن اپ ڈیٹ: نئے ملٹی پلیئر میپس، لوڈ آؤٹ میٹا اور رینکڈ انعامات',
      'defaultDescEn':
          'Call of Duty brings a fresh wave of multiplayer and Battle Royale content with new tactical maps, operator skills, and weapon blueprint rewards. SMG and assault rifle attachments have been rebalanced for competitive ranked play.\n\nPlayers can jump into seasonal playlists, complete weekly clan and squad challenges, and climb the ranked tiers for exclusive Call of Duty rewards.',
      'defaultDescUr':
          'کال آف ڈیوٹی کے نئے سیزن میں نئے ملٹی پلیئر میپس، آپریٹر اسکلز اور ویپن بلیو پرنٹس شامل کیے گئے ہیں۔ رینکڈ میچز کے لیے گنز اور اٹیچمنٹس کو مزید متوازن بنایا گیا ہے۔',
    },
    {
      'gameName': 'Clash Royale',
      'category': 'Strategy Games',
      'imageUrl': 'https://e.snmc.io/lk/f/x/88886e931ef24bc6ddad648cdcf565c8/5296160',
      'rssQuery': '%22Clash+Royale%22+Supercell+card+evolution+OR+balance+update',
      'defaultTitleEn': 'Clash Royale Latest Balance Changes & Card Evolution Meta: Top Ladder Decks and Arena Events',
      'defaultTitleUr': 'کلیش رائل نئی بیلنس اپ ڈیٹ اور کارڈ ایوولوشن میٹا: ٹاپ لیڈر ڈیکس اور ارینا ایونٹس',
      'defaultDescEn':
          'Supercell has released the latest Clash Royale arena balance update, shaking up the competitive 1v1 and 2v2 deck meta with new Card Evolutions and elixir adjustments. Path of Legends and Trophy Road players are adapting to faster cycle decks and upgraded tower troop strategies.\n\nJoin the latest seasonal challenges and tournament events to earn Evolution Shards, chests, and banner tokens.',
      'defaultDescUr':
          'سپر سیل نے کلیش رائل کی تازہ ترین بیلنس اپ ڈیٹ اور کارڈ ایوولوشن تبدیلیاں جاری کر دی ہیں جن سے ٹرافی روڈ اور پاتھ آف لیجنڈز کے ٹاپ ڈیکس میں نیا مقابلہ شروع ہو گیا ہے۔',
    },
    {
      'gameName': 'Candy Crush',
      'category': 'Offline Games',
      'imageUrl': 'https://m.media-amazon.com/images/S/compressed.photo.goodreads.com/books/1425327952i/25054190.jpg',
      'rssQuery': '%22Candy+Crush+Saga%22+OR+%22Candy+Crush%22+King+update+OR+tournament',
      'defaultTitleEn': 'Candy Crush Saga New Episode Levels, All Stars Tournament Qualifier & Sweet Booster Events Live',
      'defaultTitleUr': 'کینڈی کرش ساگا نئے ایپیسوڈ لیولز، آل اسٹارز ٹورنامنٹ اور خصوصی بوسٹر ایونٹس لائیو',
      'defaultDescEn':
          'King has added brand-new episode stages and limited-time Sweet Streak booster challenges to Candy Crush Saga. Millions of puzzle players are competing on the weekly Episode Race leaderboards to collect Gold Bars, Color Bombs, and Party Boosters.\n\nLog in to clear the newest Candy Kingdom chapters and participate in special seasonal collection events.',
      'defaultDescUr':
          'کینڈی کرش ساگا میں نئے ایپیسوڈ لیولز اور خصوصی بوسٹر چیلنجز شامل کر دیے گئے ہیں۔ کھلاڑی ہفتہ وار ایپیسوڈ ریس جیت کر گولڈ بارز اور کلر بم بوسٹرز حاصل کر سکتے ہیں۔',
    },
    {
      'gameName': 'Garena Free Fire Max',
      'category': 'Battle Royale',
      'imageUrl': 'https://i.pinimg.com/736x/9c/d7/47/9cd74769ab0b1ca1b7a7a4a06e33f402.jpg',
      'rssQuery': '%22Free+Fire+MAX%22+Garena+update+OR+Craftland+OR+event',
      'defaultTitleEn': 'Garena Free Fire MAX Ultra HD Update: Firelink Sync, Craftland Custom Rooms & Diamond Events',
      'defaultTitleUr': 'گرینا فری فائر میکس الٹرا ایچ ڈی اپ ڈیٹ: کرافٹ لینڈ کسٹم رومز، فائر لنک اور ڈائمنڈ ایونٹس',
      'defaultDescEn':
          'Garena Free Fire MAX delivers enhanced Ultra HD visual effects, upgraded weapon reload animations, and new Craftland custom room templates. With Firelink technology, Free Fire MAX players can seamlessly squad up with standard Free Fire teammates across all ranked modes.\n\nExplore the latest Free Fire MAX lobby customization features and seasonal Evo Gun skin events.',
      'defaultDescUr':
          'گرینا فری فائر میکس کی نئی اپ ڈیٹ میں الٹرا ایچ ڈی گرافکس، بہتر ویپن اینیمیشنز اور نئے کرافٹ لینڈ کسٹم روم فیچرز شامل کیے گئے ہیں جن سے اسکواڈ گیم پلے مزید شاندار ہو گیا ہے۔',
    },
    {
      'gameName': 'Clash of Clans',
      'category': 'Strategy Games',
      'imageUrl': 'https://m.media-amazon.com/images/M/MV5BYWY0OTUyOGYtYjM5NC00ODAyLTkwYzYtNWVlMzI4ZDkxMjA4XkEyXkFqcGc@._V1_.jpg',
      'rssQuery': '%22Clash+of+Clans%22+Supercell+Town+Hall+OR+Clan+War+update',
      'defaultTitleEn': 'Clash of Clans Latest Update: Hero Equipment Meta, Clan War League Strategies & Town Hall Upgrades',
      'defaultTitleUr': 'کلیش آف کلینز تازہ ترین اپ ڈیٹ: ہیرو ایکوئپمنٹ، کلین وار لیگ اور ٹاؤن ہال اپ گریڈز',
      'defaultDescEn':
          'Clash of Clans continues to evolve base-building and Clan War strategies with new Hero Equipment abilities, troop level upgrades, and defensive building balance changes. Chiefs preparing for Clan War Leagues and Capital Raids can now deploy new attack combinations.\n\nCheck out the latest Trader shop deals, Gold Pass perks, and Clan Games reward tiers this week.',
      'defaultDescUr':
          'کلیش آف کلینز میں نئے ہیرو ایکوئپمنٹ، ٹروپ اپ گریڈز اور کلین وار لیگ کے لیے نئی اسٹریٹجی تبدیلیاں متعارف کرائی گئی ہیں جن سے بیس اٹیک اور ڈیفنس مزید دلچسپ ہو گیا ہے۔',
    },
    {
      'gameName': 'Minecraft',
      'category': 'Adventure Games',
      'imageUrl': 'https://thumbs.dreamstime.com/b/minecraft-logo-online-game-dirt-block-illustrations-concept-design-isolated-186775550.jpg',
      'rssQuery': '%22Minecraft%22+Mojang+Bedrock+OR+Java+update+OR+snapshot',
      'defaultTitleEn': 'Minecraft Bedrock & Java Edition Latest Update: New Biome Features, Trial Chambers & Mob Changes',
      'defaultTitleUr': 'مائن کرافٹ بیڈراک اور جاوا ایڈیشن کی نئی اپ ڈیٹ: نئے بائیوم فیچرز، ٹرائل چیمبرز اور موب تبدیلیاں',
      'defaultDescEn':
          'Mojang Studios has released new features and performance improvements across Minecraft Bedrock and Java Editions. Builders and survival adventurers can explore expanded Trial Chambers, craft new Redstone contraptions, and test updated combat mechanics on multiplayer servers.\n\nCross-platform realms and community mod packs continue to bring new survival and creative experiences.',
      'defaultDescUr':
          'مائن کرافٹ بیڈراک اور جاوا ایڈیشن میں نئے بائیوم فیچرز، ٹرائل چیمبرز اور ملٹی پلیئر سرورز کے لیے پرفارمنس اپ ڈیٹس جاری کر دی گئی ہیں۔',
    },
    {
      'gameName': 'eFootball',
      'category': 'Sports Games',
      'imageUrl': 'https://i.ytimg.com/vi/5mLrLB1boAc/maxresdefault.jpg',
      'rssQuery': '%22eFootball%22+Konami+OR+%22EA+Sports+FC%22+football+update',
      'defaultTitleEn': 'eFootball Latest Season Update: Dream Team Epic Showtime Players, Match Pass & Co-op Football Events',
      'defaultTitleUr': 'ای فٹبال (eFootball) نیا سیزن اپ ڈیٹ: ڈریم ٹیم ایپک کھلاڑی، میچ پاس اور کوآپ فٹبال ایونٹس',
      'defaultDescEn':
          'Konami’s eFootball brings fresh weekly live player ratings, Epic and Showtime card packs, and improved dribbling and passing responsiveness for football fans. Dream Team managers can compete in Division PvP leagues and Co-op match rooms to earn eFootball Coins and Skill Trainers.\n\nUpdated club kits, stadium atmospheres, and tactical manager boosts are now live across mobile and console.',
      'defaultDescUr':
          'ای فٹبال (eFootball) میں نئے ڈریم ٹیم ایپک کارڈز، ہفتہ وار لائیو پلیئر ریٹنگز اور بہتر ڈربلنگ و پاسنگ کنٹرولز کے ساتھ نئے فٹبال ایونٹس شامل کر دیے گئے ہیں۔',
    },
    {
      'gameName': 'Asphalt 9',
      'category': 'Racing Games',
      'imageUrl': 'https://www.cybersmile.org/wp-content/uploads/2022/09/Cybersmile-x-Asphalt-9-NFT-Fundraising-campaign-announcement.png',
      'rssQuery': '%22Asphalt+9%22+OR+%22Asphalt+Legends+Unite%22+Gameloft+update',
      'defaultTitleEn': 'Asphalt 9 Legends Unite Update: New S-Class Hypercars, Cross-Play Multiplayer & Grand Prix Events',
      'defaultTitleUr': 'ایسفالٹ 9 لیجنڈز یونائٹ اپ ڈیٹ: نئی S-Class ہائپر کارز، کراس پلے ملٹی پلیئر اور گراں پری ایونٹس',
      'defaultDescEn':
          'Asphalt 9: Legends (Asphalt Legends Unite) revs up arcade racing with new S-Class and A-Class hypercar blueprints, dynamic track lighting, and cross-platform multiplayer clubs. Racers can compete in time-limited Grand Prix qualifiers and Car Hunt events to unlock rare decals and nitro upgrades.\n\nTeam up with your racing club to climb the seasonal reputation leaderboards.',
      'defaultDescUr':
          'ایسفالٹ 9 لیجنڈز میں نئی ہائپر کارز، کراس پلے ملٹی پلیئر ریسنگ اور گراں پری ایونٹس شروع ہو چکے ہیں جہاں کھلاڑی نئی کار بلیو پرنٹس ان لاک کر سکتے ہیں۔',
    },
    {
      'gameName': 'Brawl Stars',
      'category': 'Action Games',
      'imageUrl': 'https://cdna.artstation.com/p/assets/images/images/016/603/776/large/nebojsa-bosnjak-brawl-stars-logo.jpg?1552776881',
      'rssQuery': '%22Brawl+Stars%22+Supercell+Brawl+Talk+OR+Hypercharge+update',
      'defaultTitleEn': 'Brawl Stars Latest Brawl Talk Update: New Brawlers, Hypercharge Abilities & Ranked Season Skins',
      'defaultTitleUr': 'برال اسٹارز نئی برال ٹاک اپ ڈیٹ: نئے برالرز، ہائپر چارج ایبیلیٹیز اور رینکڈ سیزن اسکنز',
      'defaultDescEn':
          'Brawl Stars kicks off an action-packed season featuring newly released Brawlers, explosive Hypercharge supers, and 3v3 Gem Grab, Brawl Ball, and Showdown map rotations. Supercell has also tuned Ranked matchmaking and Mega Pig club rewards.\n\nComplete daily quests to unlock Starr Drops, Bling, and exclusive Brawl Pass skins.',
      'defaultDescUr':
          'برال اسٹارز کے نئے سیزن میں نئے برالرز، ہائپر چارج سپرز اور 3v3 برال بال و شو ڈاؤن کے نئے میپس اور اسٹار ڈراپ انعامات شامل کیے گئے ہیں۔',
    },
    {
      'gameName': 'Stumble Guys',
      'category': 'Multiplayer Games',
      'imageUrl': 'https://live-assets2.web.stumbleguys.com/cms/STG_Reward_Rush_Weekend_1920x1080_57ad1ab000.png',
      'rssQuery': '%22Stumble+Guys%22+Scopely+update+OR+map+OR+tournament',
      'defaultTitleEn': 'Stumble Guys New Knockout Maps, Special Emotes, Workshop Levels & Tournament Rewards Update',
      'defaultTitleUr': 'اسٹمبل گائز نئے ناک آؤٹ میپس، اسپیشل ایموٹس، ورکشاپ لیولز اور ٹورنامنٹ ریوارڈز اپ ڈیٹ',
      'defaultDescEn':
          'Stumble Guys brings chaotic 32-player party knockout action with brand-new obstacle elimination maps, Mythic Stumbler skins, and Ranked ability tokens. Players can also design and share custom obstacle courses in the Stumble Workshop.\n\nJump into Custom Party rooms with friends or compete in weekend Crown Rush tournaments.',
      'defaultDescUr':
          'اسٹمبل گائز کی نئی اپ ڈیٹ میں 32 کھلاڑیوں کے لیے نئے ناک آؤٹ میپس، میتھک اسکنز اور کسٹم پارٹی رومز کے نئے ٹورنامنٹ ایونٹس شامل کیے گئے ہیں۔',
    },
    {
      'gameName': 'Ludo',
      'category': 'Multiplayer Games',
      'imageUrl': 'https://static0.gamerantimages.com/wordpress/wp-content/uploads/2025/03/mixcollage-05-mar-2025-09-03-am-8578.jpg',
      'rssQuery': '%22Ludo+King%22+OR+%22Ludo%22+mobile+game+update+OR+tournament',
      'defaultTitleEn': 'Ludo King & Multiplayer Ludo Update: Quick Mode Tournaments, Voice Chat Rooms & New Dice Themes',
      'defaultTitleUr': 'لوڈو کنگ اور ملٹی پلیئر لوڈو اپ ڈیٹ: کوئیک موڈ ٹورنامنٹس، وائس چیٹ رومز اور نئے ڈائس تھیمز',
      'defaultDescEn':
          'Ludo continues to dominate casual multiplayer gaming with fast-paced Quick Ludo matches, 4-player voice chat rooms, and seasonal dice and board themes. Players can challenge friends in private room codes or climb the global weekly Ludo coin leaderboards.\n\nNew anti-disconnect protection and tournament Streak rewards are now active for all Ludo players.',
      'defaultDescUr':
          'لوڈو ملٹی پلیئر میں کوئیک موڈ ٹورنامنٹس، 4 پلیئر وائس چیٹ رومز اور نئے ڈائس و بورڈ تھیمز شامل کیے گئے ہیں جہاں کھلاڑی دوستوں کے ساتھ پرائیویٹ رومز میں مقابلہ کر سکتے ہیں۔',
    },
    {
      'gameName': '8 Ball Pool',
      'category': 'Sports Games',
      'imageUrl': 'https://static0.gamerantimages.com/wordpress/wp-content/uploads/2025/03/mixcollage-05-mar-2025-09-05-am-9226.jpg?w=1200&h=1200&fit=crop',
      'rssQuery': '%228+Ball+Pool%22+Miniclip+Pool+Pass+OR+cue+OR+tournament+update',
      'defaultTitleEn': '8 Ball Pool Latest Pool Pass Season: Legendary Cues, Championship Rings & High-Stakes Table Events',
      'defaultTitleUr': '8 بال پول نیا پول پاس سیزن: لیجنڈری کیوز، چیمپئن شپ رنگز اور ہائی اسٹیکس ٹیبل ایونٹس',
      'defaultDescEn':
          'Miniclip’s 8 Ball Pool launches its newest Pool Pass season with high-stat Legendary Cues, exclusive Championship Rings, and special 9-Ball and Cushion Shot tables. Cue sports fans can test their spin and bank-shot accuracy in tournament brackets and club leagues.\n\nWin streak challenges and daily lucky shots offer bonus Pool Coins and Cue pieces every 30-minute cycle.',
      'defaultDescUr':
          '8 بال پول کے نئے پول پاس سیزن میں نئی لیجنڈری کیوز، چیمپئن شپ رنگز اور خصوصی ٹورنامنٹ ٹیبلز متعارف کرائے گئے ہیں جہاں کھلاڑی بڑے انعامات جیت سکتے ہیں۔',
    },
  ];

  static String? detect14AppGameName(String text) {
    final lower = text.toLowerCase();
    if (lower.contains('free fire max') || lower.contains('ff max')) return 'Garena Free Fire Max';
    if (lower.contains('free fire') || lower.contains('freefire')) return 'Free Fire';
    if (lower.contains('pubg') || lower.contains('bgmi')) return 'PUBG Mobile';
    if (lower.contains('call of duty') || lower.contains('cod mobile') || lower.contains('warzone')) return 'Call Of Duty';
    if (lower.contains('clash royale')) return 'Clash Royale';
    if (lower.contains('candy crush')) return 'Candy Crush';
    if (lower.contains('clash of clans')) return 'Clash of Clans';
    if (lower.contains('minecraft')) return 'Minecraft';
    if (lower.contains('efootball') || lower.contains('pes ') || lower.contains('football') || lower.contains('ea sports fc') || lower.contains('fifa')) return 'eFootball';
    if (lower.contains('asphalt')) return 'Asphalt 9';
    if (lower.contains('brawl stars')) return 'Brawl Stars';
    if (lower.contains('stumble guys')) return 'Stumble Guys';
    if (lower.contains('ludo')) return 'Ludo';
    if (lower.contains('8 ball pool') || lower.contains('8ball pool')) return '8 Ball Pool';
    return null;
  }

  /// Build guaranteed latest news items for all 14 app games aligned with the current 30-minute auto-build slot
  static List<Map<String, dynamic>> _build14AppGamesCycleArticles() {
    final nowUtc = DateTime.now().toUtc();
    // 30-minute slot timestamp so timestamps stay stable within each 30-min cycle and refresh every 30 mins
    final int slot30MinEpochSec =
        ((nowUtc.millisecondsSinceEpoch ~/ (30 * 60 * 1000)) * (30 * 60));
    final List<Map<String, dynamic>> items = [];

    for (int i = 0; i < all14AppGamesSpecs.length; i++) {
      final spec = all14AppGamesSpecs[i];
      final String gameName = spec['gameName']!;
      final String category = spec['category']!;
      final String imageUrl = spec['imageUrl']!;
      final String titleEn = spec['defaultTitleEn']!;
      final String titleUr = spec['defaultTitleUr']!;
      final String descEn = spec['defaultDescEn']!;
      final String descUr = spec['defaultDescUr']!;

      // Offset each game by a few minutes within the current 30-minute window so they interleave naturally
      final int itemEpochSec = slot30MinEpochSec - (i * 110);
      final String isoDate =
          DateTime.fromMillisecondsSinceEpoch(itemEpochSec * 1000, isUtc: true)
              .toIso8601String();
      final String uuidId = toUuid('app14_cycle_${gameName}_$slot30MinEpochSec');

      items.add({
        'id': uuidId,
        'title': titleUr,
        'title_en': titleEn,
        'title_ur': titleUr,
        'description': descEn,
        'content_en': descEn,
        'description_ur': descUr,
        'shortDescription': descEn.split('\n\n').first,
        'titleMap': {'en': titleEn, 'ur': titleUr, 'ro': titleEn},
        'descriptionMap': {'en': descEn, 'ur': descUr, 'ro': descEn},
        'imageUrl': imageUrl,
        'image_url': imageUrl,
        'created_at': isoDate,
        'published_at': isoDate,
        'url': '',
        'sourceUrl': '',
        'gameName': gameName,
        'game': gameName,
        'category': category,
        'timestamp': itemEpochSec,
        'timeAgo': isoDate,
        'views': 180 + ((i * 73) % 640),
        'isFeatured': false,
        'isAuto': true,
        'isFree': true,
        'source': gameName,
        'appId': 0,
        'appid': 0,
      });
    }
    return items;
  }

  /// Background 30-minute auto-fetcher for all 14 app games.
  /// Runs asynchronously without blocking UI or slowing down any screen.
  static Future<void> syncAll14AppGamesNewsInBackground({bool force = false}) async {
    if (_isSyncing14Games) return;
    final now = DateTime.now();
    if (!force &&
        _last14GamesSyncTime != null &&
        now.difference(_last14GamesSyncTime!).inMinutes < 28) {
      return;
    }

    try {
      final prefs = await SharedPreferences.getInstance();
      final int lastMs = prefs.getInt('last_14_games_auto_sync_ms') ?? 0;
      if (!force &&
          lastMs > 0 &&
          now.millisecondsSinceEpoch - lastMs < 28 * 60 * 1000) {
        _last14GamesSyncTime = DateTime.fromMillisecondsSinceEpoch(lastMs);
        return;
      }

      _isSyncing14Games = true;
      _last14GamesSyncTime = now;
      await prefs.setInt('last_14_games_auto_sync_ms', now.millisecondsSinceEpoch);

      // Fetch live Google News RSS for the 14 games in a single combined lightweight request
      final combinedRssUrl = Uri.parse(
        'https://news.google.com/rss/search?q=%22Free+Fire%22+OR+%22Free+Fire+MAX%22+OR+%22PUBG+Mobile%22+OR+%22Call+of+Duty+Mobile%22+OR+%22Clash+Royale%22+OR+%22Candy+Crush%22+OR+%22Clash+of+Clans%22+OR+%22Minecraft%22+OR+%22eFootball%22+OR+%22Asphalt+9%22+OR+%22Brawl+Stars%22+OR+%22Stumble+Guys%22+OR+%22Ludo+King%22+OR+%228+Ball+Pool%22&hl=en-US&gl=US&ceid=US:en',
      );

      final res = await http
          .get(
            combinedRssUrl,
            headers: {
              'User-Agent':
                  'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 Chrome/122.0.0.0 Mobile Safari/537.36',
              'Accept': 'application/rss+xml, application/xml, text/xml, */*',
            },
          )
          .timeout(const Duration(seconds: 6));

      if (res.statusCode == 200 && res.body.isNotEmpty) {
        final itemReg = RegExp(r'<item[\s\S]*?<\/item>', caseSensitive: false);
        final matches = itemReg.allMatches(res.body).take(20);
        for (final m in matches) {
          final block = m.group(0) ?? '';
          if (block.isEmpty) continue;
          final titleMatch =
              RegExp(r'<title[^>]*>([\s\S]*?)<\/title>', caseSensitive: false)
                  .firstMatch(block);
          final linkMatch =
              RegExp(r'<link[^>]*>([\s\S]*?)<\/link>', caseSensitive: false)
                  .firstMatch(block);
          final pubDateMatch =
              RegExp(r'<pubDate[^>]*>([\s\S]*?)<\/pubDate>', caseSensitive: false)
                  .firstMatch(block);

          String rawTitle = (titleMatch?.group(1) ?? '')
              .replaceAll('<![CDATA[', '')
              .replaceAll(']]>', '')
              .replaceAll('&amp;', '&')
              .replaceAll('&quot;', '"')
              .replaceAll('&#39;', "'")
              .replaceAll(RegExp(r'\s*-\s*[^-]+$'), '')
              .trim();
          final String link = (linkMatch?.group(1) ?? '').trim();
          if (rawTitle.length < 12) continue;

          final String? matchedGame = detect14AppGameName(rawTitle);
          if (matchedGame == null) continue;

          final spec = all14AppGamesSpecs.firstWhere(
            (s) => s['gameName'] == matchedGame,
            orElse: () => all14AppGamesSpecs.first,
          );
          final String cat = spec['category'] ?? 'Multiplayer Games';
          final String fallbackImg = spec['imageUrl'] ?? '';
          final String baseDesc = spec['defaultDescEn'] ?? '';
          final String fullDesc = '$rawTitle\n\n$baseDesc';
          final String shortDesc =
              fullDesc.length > 260 ? '${fullDesc.substring(0, 260)}...' : fullDesc;

          DateTime pubDate = DateTime.now().toUtc();
          final String pubStr = (pubDateMatch?.group(1) ?? '').trim();
          if (pubStr.isNotEmpty) {
            try {
              pubDate = HttpDate.parse(pubStr).toUtc();
            } catch (_) {}
          }
          final String pubIso = pubDate.toIso8601String();
          final int pubTs = (pubDate.millisecondsSinceEpoch / 1000).floor();
          final String uuidId = toUuid('live14_${matchedGame}_$rawTitle');

          final payload = <String, dynamic>{
            'id': uuidId,
            'title': rawTitle,
            'description': fullDesc,
            'shortDescription': shortDesc,
            'titleMap': {'en': rawTitle, 'ur': rawTitle, 'ro': rawTitle},
            'descriptionMap': {'en': fullDesc, 'ur': fullDesc, 'ro': fullDesc},
            'imageUrl': fallbackImg,
            'image_url': fallbackImg,
            'created_at': pubIso,
            'published_at': pubIso,
            'url': link,
            'sourceUrl': link,
            'gameName': matchedGame,
            'category': cat,
            'timestamp': pubTs,
            'timeAgo': pubIso,
            'views': 140 + (rawTitle.hashCode.abs() % 420),
            'isFeatured': false,
            'isAuto': true,
            'isFree': false,
            'source': matchedGame,
            'appId': 0,
            'appid': 0,
          };

          try {
            await client
                .from('steam_news')
                .upsert(payload, onConflict: 'id')
                .timeout(const Duration(seconds: 3));
          } catch (_) {}
        }
      }
      // Invalidate memory cache so next read includes newly synced 14-game items
      _lastNewsMemoryFetch = null;
    } catch (e) {
      debugPrint('Background 14-games 30-min sync notice: $e');
    } finally {
      _isSyncing14Games = false;
    }
  }

  static Future<List<Map<String, dynamic>>> getSteamNews({
    int limit = 50,
    bool forceRefresh = false,
  }) async {
    // Trigger non-blocking 30-minute background sync for all 14 games if due
    unawaited(syncAll14AppGamesNewsInBackground(force: false));

    final now = DateTime.now();
    if (!forceRefresh &&
        _cachedMergedNews.isNotEmpty &&
        _lastNewsMemoryFetch != null &&
        now.difference(_lastNewsMemoryFetch!).inSeconds < 300) {
      return _cachedMergedNews.take(limit).toList();
    }

    List<Map<String, dynamic>> dbSteamNews = [];
    try {
      final res = await client
          .from('steam_news')
          .select(
            'id, title, title_en, title_ur, description, shortDescription, summary, content_en, description_ur, imageUrl, image_url, source, sourceUrl, source_url, url, game, gameName, category, views, created_at, published_at, timestamp',
          )
          .not('description', 'is', null)
          .order('created_at', ascending: false)
          .limit(limit)
          .timeout(const Duration(seconds: 6));
      if (res is List) {
        dbSteamNews = List<Map<String, dynamic>>.from(res);
      }
    } catch (e) {
      debugPrint('Selective steam_news query note, falling back: $e');
      try {
        final res = await client
            .from('steam_news')
            .select()
            .not('description', 'is', null)
            .order('created_at', ascending: false)
            .limit(limit)
            .timeout(const Duration(seconds: 6));
        if (res is List) {
          dbSteamNews = List<Map<String, dynamic>>.from(res);
        }
      } catch (_) {
        try {
          dbSteamNews = await query(
            'steam_news',
            order: 'created_at.desc',
            limit: limit,
          );
        } catch (_) {}
      }
    }

    // Track which of the 14 core app games already exist in dbSteamNews
    final Set<String> present14Games = {};
    for (final row in dbSteamNews) {
      final gName = (row['gameName'] ?? row['game'] ?? row['category'] ?? '').toString();
      final title = (row['title'] ?? '').toString();
      final detected = detect14AppGameName('$gName $title');
      if (detected != null) {
        present14Games.add(detected);
      }
    }

    // Ensure all 14 app games are present in the feed cycle alongside general gaming news
    final List<Map<String, dynamic>> cycle14Items = _build14AppGamesCycleArticles();
    final List<Map<String, dynamic>> missing14Items = cycle14Items
        .where((item) => !present14Games.contains(item['gameName']))
        .toList();

    // Interleave general news and the 14 app games so the feed shows a balanced mix
    final List<Map<String, dynamic>> merged = [];
    int generalIdx = 0;
    int app14Idx = 0;
    while (generalIdx < dbSteamNews.length || app14Idx < missing14Items.length) {
      // Add 2 general / DB news items
      for (int k = 0; k < 2 && generalIdx < dbSteamNews.length; k++) {
        merged.add(dbSteamNews[generalIdx++]);
      }
      // Add 1 of the 14 app games news items
      if (app14Idx < missing14Items.length) {
        merged.add(missing14Items[app14Idx++]);
      }
    }

    _cachedMergedNews = merged;
    _lastNewsMemoryFetch = now;
    return merged.take(limit).toList();
  }

  // STORAGE — Client-side compressed upload using Supabase SDK
  static Future<String?> uploadFile({
    required File file,
    String? folder,
    String bucket = bucketUploads,
    String? customFileName,
    int? maxDimension,
    int quality = ImageCompressionService.defaultQuality,
  }) async {
    try {
      if (!await file.exists()) {
        debugPrint('❌ [uploadFile] File does not exist: ${file.path}');
        return null;
      }

      final rawBytes = await file.readAsBytes();
      final rawExtension = file.path.split('.').last.toLowerCase();
      final bool isCompressibleImage = const {
        'jpg',
        'jpeg',
        'png',
        'webp',
        'heic',
      }.contains(rawExtension);

      final bool isAvatarOrLogo = ImageCompressionService.isAvatarOrLogoTarget(
        bucket: bucket,
        folder: folder,
        fileName: customFileName,
      );
      final int targetMaxDim = maxDimension ??
          (isAvatarOrLogo
              ? ImageCompressionService.avatarMaxDimension
              : ImageCompressionService.postMaxDimension);
      final int targetMaxBytes = isAvatarOrLogo
          ? ImageCompressionService.avatarMaxBytes
          : ImageCompressionService.postMaxBytes;

      final Uint8List fileBytes = isCompressibleImage
          ? await ImageCompressionService.compressBytes(
              rawBytes,
              maxDimension: targetMaxDim,
              quality: quality,
              maxBytes: targetMaxBytes,
            )
          : rawBytes;

      final String extension = isCompressibleImage ? 'jpg' : rawExtension;
      final timestamp = DateTime.now().millisecondsSinceEpoch;
      String fileName = customFileName ??
          'file_${timestamp}_${fileBytes.length}.$extension';
      if (isCompressibleImage &&
          customFileName != null &&
          !fileName.toLowerCase().endsWith('.jpg') &&
          !fileName.toLowerCase().endsWith('.jpeg')) {
        final dotIdx = fileName.lastIndexOf('.');
        fileName = dotIdx > 0 ? '${fileName.substring(0, dotIdx)}.jpg' : '$fileName.jpg';
      }
      final path =
          folder != null && folder.isNotEmpty ? '$folder/$fileName' : fileName;

      final mimeType = _getMimeType(extension);

      await _supabase.storage.from(bucket).uploadBinary(
            path,
            fileBytes,
            fileOptions: FileOptions(
              upsert: true,
              contentType: mimeType,
              cacheControl: '31536000',
            ),
          );

      final publicUrl = _supabase.storage.from(bucket).getPublicUrl(path);
      debugPrint(
        '✅ [uploadFile] Success (${fileBytes.length} bytes): $publicUrl',
      );
      return publicUrl;
    } on StorageException catch (e) {
      debugPrint('❌ [uploadFile] StorageException: ${e.message}');
      debugPrint('❌ [uploadFile] StatusCode: ${e.statusCode}');
      debugPrint('❌ [uploadFile] Bucket: $bucket');
      return null;
    } catch (e) {
      debugPrint('❌ [uploadFile] Unknown error: $e');
      return null;
    }
  }

  static String _getMimeType(String extension) {
    switch (extension) {
      case 'png':
        return 'image/png';
      case 'gif':
        return 'image/gif';
      case 'webp':
        return 'image/webp';
      case 'mp4':
        return 'video/mp4';
      default:
        return 'image/jpeg';
    }
  }

  // AUTH
  static Future<Map<String, dynamic>?> signUpWithEmail({
    required String email,
    required String password,
    Map<String, dynamic>? userMetadata,
  }) async {
    try {
      final uri = Uri.parse('$supabaseUrl/auth/v1/signup');
      final body = {
        'email': email.trim(),
        'password': password,
        if (userMetadata != null) 'data': userMetadata,
      };
      final response = await http.post(
        uri,
        headers: {..._headers, 'Content-Type': 'application/json'},
        body: jsonEncode(body),
      );
      final data = jsonDecode(response.body);
      if (response.statusCode == 200 || response.statusCode == 201) {
        await _saveAuthToken(data);
        return data;
      } else {
        return {'error': data['error_description'] ?? data['msg'] ?? 'sign_up_failed'.tr()};
      }
    } catch (e) {
      return {'error': e.toString()};
    }
  }

  static Future<Map<String, dynamic>?> signInWithEmail({
    required String email,
    required String password,
  }) async {
    try {
      final uri = Uri.parse('$supabaseUrl/auth/v1/token?grant_type=password');
      final body = {'email': email.trim(), 'password': password};
      final response = await http.post(
        uri,
        headers: {..._headers, 'Content-Type': 'application/json'},
        body: jsonEncode(body),
      );
      final data = jsonDecode(response.body);
      if (response.statusCode == 200) {
        await _saveAuthToken(data);
        return data;
      } else {
        return {'error': data['error_description'] ?? data['msg'] ?? 'login_failed'.tr()};
      }
    } catch (e) {
      return {'error': e.toString()};
    }
  }

  static Future<void> signOut() async {
    final prefs = await SharedPreferences.getInstance();
    final token = prefs.getString('supabase_access_token');
    if (token != null) {
      try {
        final uri = Uri.parse('$supabaseUrl/auth/v1/logout');
        await http.post(uri, headers: {..._headers, 'Authorization': 'Bearer $token'});
      } catch (e) {}
    }
    try {
      await client.auth.signOut();
    } catch (_) {}
    await prefs.remove('supabase_access_token');
    await prefs.remove('supabase_refresh_token');
    await prefs.remove('supabase_user_id');
  }

  static Future<void> _saveAuthToken(Map<String, dynamic> data) async {
    final prefs = await SharedPreferences.getInstance();
    if (data['access_token'] != null) {
      await prefs.setString('supabase_access_token', data['access_token'].toString());
    }
    final String? refreshToken = data['refresh_token']?.toString().trim();
    if (refreshToken != null && refreshToken.isNotEmpty) {
      await prefs.setString('supabase_refresh_token', refreshToken);
      try {
        await client.auth.setSession(refreshToken);
      } catch (e) {
        debugPrint('[SupabaseService] setSession sync warning: $e');
      }
    }
    if (data['user'] != null && data['user']['id'] != null) {
      await prefs.setString('supabase_user_id', data['user']['id'].toString());
    }
  }

  /// Ensures a valid, non-expired authenticated Supabase Auth session exists
  /// (never falling back to anon) and returns the exact authenticated `auth.uid()`.
  /// Returns `null` if no authenticated session can be restored.
  static Future<String?> ensureAuthenticatedUserId() async {
    try {
      Session? session = client.auth.currentSession;
      User? user = client.auth.currentUser;

      if (session != null && session.isExpired) {
        try {
          final refreshed = await client.auth.refreshSession();
          session = refreshed.session ?? client.auth.currentSession;
          user = refreshed.user ?? client.auth.currentUser;
        } catch (e) {
          debugPrint('[SupabaseService] refreshSession failed: $e');
        }
      }

      if (user == null || session == null) {
        try {
          final prefs = await SharedPreferences.getInstance();
          final savedRefresh = prefs.getString('supabase_refresh_token')?.trim();
          if (savedRefresh != null && savedRefresh.isNotEmpty) {
            final restored = await client.auth.setSession(savedRefresh);
            session = restored.session ?? client.auth.currentSession;
            user = restored.user ?? client.auth.currentUser;
          }
        } catch (e) {
          debugPrint('[SupabaseService] restore saved refresh token failed: $e');
        }
      }

      if (user == null || session == null || session.isExpired) {
        try {
          final refreshed = await client.auth.refreshSession();
          session = refreshed.session ?? client.auth.currentSession;
          user = refreshed.user ?? client.auth.currentUser;
        } catch (_) {}
      }

      final String? uid = user?.id.trim();
      if (uid != null && uid.isNotEmpty && session != null && !session.isExpired) {
        return uid;
      }
    } catch (e) {
      debugPrint('[SupabaseService] ensureAuthenticatedUserId error: $e');
    }
    return null;
  }

  static Future<String?> getCurrentUserId() async {
    final authUid = client.auth.currentUser?.id.trim();
    if (authUid != null && authUid.isNotEmpty) {
      return authUid;
    }
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString('supabase_user_id');
  }

  static Future<String?> getAccessToken() async {
    final sessionToken = client.auth.currentSession?.accessToken.trim();
    if (sessionToken != null && sessionToken.isNotEmpty) {
      return sessionToken;
    }
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString('supabase_access_token');
  }

  static Future<Map<String, String>> getAuthHeaders() async {
    final token = await getAccessToken();
    if (token != null && token.isNotEmpty) {
      return {'apikey': supabaseAnonKey, 'Authorization': 'Bearer $token'};
    }
    return Map<String, String>.from(_headers);
  }

  // CRUD
  static Future<bool> insert(String table, Map<String, dynamic> row) async {
    try {
      final uri = Uri.parse('$supabaseUrl/rest/v1/$table');
      final response = await http.post(
        uri,
        headers: {..._headers, 'Content-Type': 'application/json', 'Prefer': 'return=representation'},
        body: jsonEncode(row),
      );
      return response.statusCode == 201 || response.statusCode == 200;
    } catch (e) {
      return false;
    }
  }

  static Future<bool> update(
    String table,
    Map<String, dynamic> row, [
    String? column,
    String? value,
    Map<String, String>? filters,
  ]) async {
    try {
      String queryParams = '';
      if (column != null && value != null) {
        queryParams = '$column=eq.$value';
      } else if (filters != null && filters.isNotEmpty) {
        queryParams = filters.entries.map((e) => '${e.key}=${e.value}').join('&');
      }
      final uri = Uri.parse('$supabaseUrl/rest/v1/$table?$queryParams');
      final response = await http.patch(
        uri,
        headers: {..._headers, 'Content-Type': 'application/json', 'Prefer': 'return=representation'},
        body: jsonEncode(row),
      );
      return response.statusCode == 200 || response.statusCode == 204;
    } catch (e) {
      return false;
    }
  }

  static Future<List<Map<String, dynamic>>> query(
    String table, {
    String select = '*',
    String? order,
    int? limit,
    Map<String, String>? filters,
  }) async {
    try {
      var queryParams = 'select=$select';
      if (order != null) queryParams += '&order=$order';
      if (limit != null) queryParams += '&limit=$limit';
      if (filters != null) {
        filters.forEach((k, v) {
          queryParams += '&$k=$v';
        });
      }
      final uri = Uri.parse('$supabaseUrl/rest/v1/$table?$queryParams');
      final response = await http.get(uri, headers: _headers);
      if (response.statusCode == 200) {
        final decoded = jsonDecode(response.body);
        if (decoded is List) {
          return decoded.map((e) => Map<String, dynamic>.from(e as Map)).toList();
        }
      }
    } catch (e) {}
    return [];
  }

  static Future<bool> delete(
    String table, [
    String? column,
    String? value,
    Map<String, String>? filters,
  ]) async {
    try {
      String queryParams = '';
      if (column != null && value != null) {
        queryParams = '$column=eq.$value';
      } else if (filters != null && filters.isNotEmpty) {
        queryParams = filters.entries.map((e) => '${e.key}=${e.value}').join('&');
      }
      final uri = Uri.parse('$supabaseUrl/rest/v1/$table?$queryParams');
      final response = await http.delete(uri, headers: _headers);
      return response.statusCode == 200 || response.statusCode == 204;
    } catch (e) {
      return false;
    }
  }

  // USERS
  static Future<bool> upsertUser(Map<String, dynamic> userData) async {
    try {
      final headers = await getAuthHeaders();
      final uri = Uri.parse('$supabaseUrl/rest/v1/users');
      final response = await http.post(
        uri,
        headers: {...headers, 'Content-Type': 'application/json', 'Prefer': 'resolution=merge-duplicates,return=representation'},
        body: jsonEncode(userData),
      );
      return response.statusCode == 201 || response.statusCode == 200;
    } catch (e) {
      return false;
    }
  }

  static Future<Map<String, dynamic>?> getUser(String uid) async {
    final list = await query('users', filters: {'uid': 'eq.$uid'}, limit: 1);
    if (list.isNotEmpty) return list.first;
    final uuidRegex = RegExp(r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$');
    if (uuidRegex.hasMatch(uid)) {
      final listById = await query('users', filters: {'id': 'eq.$uid'}, limit: 1);
      if (listById.isNotEmpty) return listById.first;
    }
    return null;
  }

  // POSTS
  static Future<Map<String, dynamic>?> savePost(Map<String, dynamic> postData) async {
    try {
      String? userId = postData['user_id']?.toString();
      final uuidRegex = RegExp(r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$');
      if (userId == null || !uuidRegex.hasMatch(userId)) {
        final currentSbId = await getCurrentUserId();
        if (currentSbId != null && uuidRegex.hasMatch(currentSbId)) {
          userId = currentSbId;
        } else {
          return null;
        }
      }
      final response = await _supabase.from('posts').insert({
        'user_id': userId,
        'content': postData['content'],
        'image_url': postData['image_url'],
        'video_url': postData['video_url'],
        'game': postData['game'] ?? 'all_games'.tr(),
        'media_url': postData['media_url'] ?? postData['image_url'] ?? postData['video_url'],
        'likes_count': 0,
        'comments_count': 0,
      }).select().single();
      return response;
    } catch (e) {
      return null;
    }
  }

  static Future<List<Map<String, dynamic>>> getPosts({int limit = 50, String? gameFilter}) async {
    final Map<String, String> filters = {};
    if (gameFilter != null && gameFilter != 'All' && gameFilter != 'all_games'.tr()) {
      filters['game'] = 'eq.$gameFilter';
    }
    return await query('posts', filters: filters.isNotEmpty ? filters : null, order: 'created_at.desc', limit: limit);
  }

  // LIKES
  static Future<bool> toggleLike({required String postId, required String userId, String? username}) async {
    try {
      final existing = await query('likes', filters: {'post_id': 'eq.$postId', 'user_id': 'eq.$userId'}, limit: 1);
      if (existing.isNotEmpty) {
        final delUri = Uri.parse('$supabaseUrl/rest/v1/likes?post_id=eq.$postId&user_id=eq.$userId');
        await http.delete(delUri, headers: _headers);
        return false;
      } else {
        await insert('likes', {
          'post_id': postId,
          'user_id': userId,
          if (username != null) 'username': username,
          'created_at': DateTime.now().toIso8601String(),
        });
        return true;
      }
    } catch (e) {
      return false;
    }
  }

  static Future<bool> isPostLiked(String postId, String userId) async {
    final existing = await query('likes', filters: {'post_id': 'eq.$postId', 'user_id': 'eq.$userId'}, limit: 1);
    return existing.isNotEmpty;
  }

  // COMMENTS
  static Future<bool> addComment({
    required String postId,
    required String userId,
    required String username,
    String? userAvatar,
    required String content,
  }) async {
    return await insert('comments', {
      'comment_id': 'c_${DateTime.now().millisecondsSinceEpoch}',
      'post_id': postId,
      'user_id': userId,
      'username': username,
      'user_avatar': userAvatar ?? '',
      'content': content,
      'created_at': DateTime.now().toIso8601String(),
    });
  }

  static Future<List<Map<String, dynamic>>> getComments(String postId) async {
    return await query('comments', filters: {'post_id': 'eq.$postId'}, order: 'created_at.asc');
  }

  // TEAMS
  static Future<bool> saveTeam(Map<String, dynamic> teamData) async {
    try {
      final uri = Uri.parse('$supabaseUrl/rest/v1/teams');
      final response = await http.post(
        uri,
        headers: {..._headers, 'Content-Type': 'application/json', 'Prefer': 'resolution=merge-duplicates,return=representation'},
        body: jsonEncode(teamData),
      );
      return response.statusCode == 201 || response.statusCode == 200;
    } catch (e) {
      return false;
    }
  }

  static Future<List<Map<String, dynamic>>> getTeams({String? gameFilter}) async {
    final Map<String, String> filters = {};
    if (gameFilter != null && gameFilter != 'All') {
      filters['game'] = 'eq.$gameFilter';
    }
    return await query('teams', filters: filters.isNotEmpty ? filters : null, order: 'created_at.desc');
  }

  static Future<Map<String, dynamic>?> getTeam(String teamId) async {
    final list = await query('teams', filters: {'team_id': 'eq.$teamId'}, limit: 1);
    return list.isNotEmpty ? list.first : null;
  }

  // TEAM MEMBERS
  static Future<bool> addTeamMember({
    required String teamId,
    required String userId,
    required String username,
    String? role,
  }) async {
    final effectiveRole = role ?? 'member'.tr();
    return await insert('team_members', {
      'team_id': teamId,
      'user_id': userId,
      'username': username,
      'role': effectiveRole,
      'joined_at': DateTime.now().toIso8601String(),
    });
  }

  static Future<bool> removeTeamMember(String teamId, String userId) async {
    try {
      final uri = Uri.parse('$supabaseUrl/rest/v1/team_members?team_id=eq.$teamId&user_id=eq.$userId');
      final resp = await http.delete(uri, headers: _headers);
      return resp.statusCode == 200 || resp.statusCode == 204;
    } catch (e) {
      return false;
    }
  }

  static Future<List<Map<String, dynamic>>> getTeamMembers(String teamId) async {
    return await query('team_members', filters: {'team_id': 'eq.$teamId'}, order: 'joined_at.asc');
  }

  // TEAM JOIN REQUESTS
  static Future<bool> createTeamJoinRequest({
    required String teamId,
    String? teamName,
    required String userId,
    required String username,
    String? userAvatar,
  }) async {
    final tUuid = toUuid(teamId);
    final effectiveSupabaseUid = client.auth.currentUser?.id ?? toUuid(userId);
    try {
      await client.from('team_join_requests').insert({
        'team_id': tUuid,
        'user_id': effectiveSupabaseUid,
        'status': 'pending',
      });
      return true;
    } catch (e) {}
    return await insert('team_join_requests', {
      'team_id': tUuid,
      'user_id': effectiveSupabaseUid,
      'status': 'pending',
    });
  }

  static Future<bool> updateTeamJoinRequestStatus(String teamId, String userId, String status) async {
    try {
      final uri = Uri.parse('$supabaseUrl/rest/v1/team_join_requests?team_id=eq.$teamId&user_id=eq.$userId');
      final resp = await http.patch(
        uri,
        headers: {..._headers, 'Content-Type': 'application/json'},
        body: jsonEncode({'status': status}),
      );
      return resp.statusCode == 200 || resp.statusCode == 204;
    } catch (e) {
      return false;
    }
  }

  static Future<List<Map<String, dynamic>>> getTeamJoinRequests(String teamId) async {
    return await query('team_join_requests', filters: {'team_id': 'eq.$teamId', 'status': 'eq.pending'});
  }

  // TEAM MATCHES
  static Future<bool> upsertTeamMatch(Map<String, dynamic> matchData) async {
    try {
      final uri = Uri.parse('$supabaseUrl/rest/v1/team_matches');
      final response = await http.post(
        uri,
        headers: {..._headers, 'Content-Type': 'application/json', 'Prefer': 'resolution=merge-duplicates,return=representation'},
        body: jsonEncode(matchData),
      );
      return response.statusCode == 201 || response.statusCode == 200;
    } catch (e) {
      return false;
    }
  }

  static Future<List<Map<String, dynamic>>> getTeamMatches({String? status}) async {
    final Map<String, String> filters = {};
    if (status != null && status != 'All') {
      filters['status'] = 'eq.$status';
    }
    return await query('team_matches', filters: filters.isNotEmpty ? filters : null, order: 'match_time.desc');
  }

  static Future<Map<String, dynamic>?> getTeamMatch(String matchId) async {
    final list = await query('team_matches', filters: {'match_id': 'eq.$matchId'}, limit: 1);
    return list.isNotEmpty ? list.first : null;
  }

  // MATCH CHAT
  static Future<bool> sendMatchChatMessage({
    required String matchId,
    String? roomId,
    required String senderId,
    required String senderName,
    String? senderAvatar,
    required String message,
    String? imageUrl,
    String messageType = 'text',
  }) async {
    return await insert('match_chat', {
      'match_id': matchId,
      if (roomId != null) 'room_id': roomId,
      'sender_id': senderId,
      'sender_name': senderName,
      'sender_avatar': senderAvatar ?? '',
      'message': message,
      if (imageUrl != null && imageUrl.isNotEmpty) 'image_url': imageUrl,
      'message_type': messageType,
      'created_at': DateTime.now().toIso8601String(),
    });
  }

  static Future<List<Map<String, dynamic>>> getMatchChat(String matchId, {int limit = 50}) async {
    return await query('match_chat', filters: {'match_id': 'eq.$matchId'}, order: 'created_at.asc', limit: limit);
  }

  // ROOMS
  static Future<bool> saveRoom(Map<String, dynamic> roomData) async {
    try {
      final uri = Uri.parse('$supabaseUrl/rest/v1/rooms');
      final response = await http.post(
        uri,
        headers: {..._headers, 'Content-Type': 'application/json', 'Prefer': 'resolution=merge-duplicates,return=representation'},
        body: jsonEncode(roomData),
      );
      return response.statusCode == 201 || response.statusCode == 200;
    } catch (e) {
      return false;
    }
  }

  static Future<List<Map<String, dynamic>>> getRooms({String? status, String? gameFilter}) async {
    final Map<String, String> filters = {};
    if (status != null && status != 'All') {
      filters['status'] = 'eq.$status';
    }
    if (gameFilter != null && gameFilter != 'All') {
      filters['game'] = 'eq.$gameFilter';
    }
    return await query('rooms', filters: filters.isNotEmpty ? filters : null, order: 'created_at.desc');
  }

  // ROOM MEMBERS
  static Future<bool> addRoomMember(Map<String, dynamic> memberData) async {
    try {
      final uri = Uri.parse('$supabaseUrl/rest/v1/room_members');
      final response = await http.post(
        uri,
        headers: {..._headers, 'Content-Type': 'application/json', 'Prefer': 'resolution=merge-duplicates,return=representation'},
        body: jsonEncode(memberData),
      );
      return response.statusCode == 201 || response.statusCode == 200;
    } catch (e) {
      return false;
    }
  }

  static Future<List<Map<String, dynamic>>> getRoomMembers(String roomId) async {
    return await query('room_members', filters: {'room_id': 'eq.$roomId'}, order: 'joined_at.asc');
  }

  // COIN TRANSACTIONS
  static Future<bool> recordCoinTransaction({
    required String userId,
    required int amount,
    required String type,
    String? description,
    int? balanceAfter,
    String? referenceId,
  }) async {
    return await insert('coin_transactions', {
      'user_id': userId,
      'amount': amount,
      'type': type,
      'description': description ?? '',
      if (balanceAfter != null) 'balance_after': balanceAfter,
      if (referenceId != null) 'reference_id': referenceId,
      'created_at': DateTime.now().toIso8601String(),
    });
  }

  static Future<List<Map<String, dynamic>>> getUserCoinTransactions(String userId, {int limit = 50}) async {
    return await query('coin_transactions', filters: {'user_id': 'eq.$userId'}, order: 'created_at.desc', limit: limit);
  }

  // NOTIFICATIONS
  static Future<bool> sendNotification(Map<String, dynamic> notifData) async {
    return await insert('notifications', {
      'user_id': notifData['user_id'] ?? notifData['userId'] ?? '',
      'title': notifData['title'] ?? '',
      'body': notifData['body'] ?? notifData['message'] ?? '',
      'type': notifData['type'] ?? 'general',
      if (notifData['data'] != null) 'data': notifData['data'],
      'is_read': false,
      'created_at': DateTime.now().toIso8601String(),
    });
  }

  static Future<List<Map<String, dynamic>>> getUserNotifications(String userId, {int limit = 50}) async {
    return await query('notifications', filters: {'user_id': 'eq.$userId'}, order: 'created_at.desc', limit: limit);
  }

  // REALTIME STREAMS
  static Stream<List<Map<String, dynamic>>> getMatchChatStream(String matchId) {
    Stream<List<Map<String, dynamic>>> stream() async* {
      while (true) {
        final messages = await query(
          'match_chat',
          filters: {'match_id': 'eq.$matchId'},
          order: 'created_at.asc',
          limit: 50,
        );
        yield messages;
        await Future.delayed(const Duration(seconds: 12));
      }
    }

    return stream().asBroadcastStream();
  }

  static Stream<List<Map<String, dynamic>>> getChatMessagesStream(String roomId) => getMatchChatStream(roomId);

  static Stream<Map<String, dynamic>?> getTeamMatchStream(String matchId) {
    Stream<Map<String, dynamic>?> stream() async* {
      while (true) {
        final matches = await query(
          'team_matches',
          filters: {'match_id': 'eq.$matchId'},
          limit: 1,
        );
        yield matches.isNotEmpty ? matches.first : null;
        await Future.delayed(const Duration(seconds: 15));
      }
    }

    return stream().asBroadcastStream();
  }

  // ============================================================
  // ADMIN METHODS
  // ============================================================
  static Future<bool> isAdmin(String userId) async {
    try {
      final user = await query('users', filters: {'id': 'eq.$userId'}, limit: 1);
      if (user.isEmpty) return false;
      final data = user.first;
      return data['is_admin'] == true || data['isAdmin'] == true;
    } catch (e) {
      return false;
    }
  }

  static Future<bool> isCurrentUserAdmin() async {
    try {
      final userId = client.auth.currentUser?.id;
      if (userId == null) return false;
      return await isAdmin(userId);
    } catch (e) {
      return false;
    }
  }

  static Future<Map<String, int>> getAdminStats() async {
    int totalUsers = 0;
    int totalPosts = 0;
    int totalReports = 0;
    int totalCoins = 0;

    try {
      final users = await query('users', select: 'id,coins', limit: 1000);
      totalUsers = users.length;
      for (final u in users) {
        totalCoins += (u['coins'] as num?)?.toInt() ?? 0;
      }
    } catch (e) {}

    try {
      final posts = await query('posts', select: 'id', limit: 1000);
      totalPosts = posts.length;
    } catch (e) {}

    try {
      final reports = await query('reports', limit: 1000);
      totalReports = reports.where(isRealModerationReport).length;
    } catch (e) {}

    return {
      'totalUsers': totalUsers,
      'totalPosts': totalPosts,
      'totalReports': totalReports,
      'totalCoins': totalCoins,
    };
  }

  static bool _didCleanupStaleRedeemReports = false;

  /// Returns true only for genuine user/post moderation reports (filters out legacy REDEEM_REQUEST entries)
  static bool isRealModerationReport(Map<String, dynamic> r) {
    final reason = (r['reason'] ?? '').toString().trim().toUpperCase();
    final targetId = (r['target_id'] ?? '').toString().trim().toUpperCase();
    final targetType = (r['target_type'] ?? '').toString().trim().toUpperCase();
    final details = (r['details'] ?? '').toString().trim().toUpperCase();
    if (reason.contains('REDEEM_REQUEST') ||
        targetId.contains('REDEEM') ||
        targetType.contains('REDEEM') ||
        details.contains('REDEEM REQUEST:')) {
      return false;
    }
    return true;
  }

  /// Cleans up any legacy automatic REDEEM_REQUEST rows from the reports table once per session
  static Future<void> _cleanupStaleRedeemRequestReports() async {
    if (_didCleanupStaleRedeemReports) return;
    _didCleanupStaleRedeemReports = true;
    try {
      await client.from('reports').delete().eq('reason', 'REDEEM_REQUEST');
    } catch (_) {}
  }

  static Future<List<Map<String, dynamic>>> getReports() async {
    await _cleanupStaleRedeemRequestReports();
    final rows = await query('reports', order: 'created_at.desc', limit: 100);
    return rows.where(isRealModerationReport).toList();
  }

  static Future<bool> updateReport({
    required String reportId,
    required String status,
  }) async {
    return await update('reports', {'status': status}, 'id', reportId);
  }

  static Future<bool> deleteReport(String reportId) async {
    return await delete('reports', 'id', reportId);
  }

  static Future<bool> banUser({
    required String userId,
    required String adminId,
    String? reason,
    String? username,
  }) async {
    return await _setUserBanStatus(
      userId: userId,
      isBanned: true,
      adminId: adminId,
      reason: reason ?? 'Violating community guidelines',
      username: username,
    );
  }

  static Future<bool> unbanUser(String userId, {String? username}) async {
    return await _setUserBanStatus(
      userId: userId,
      isBanned: false,
      username: username,
    );
  }

  static void _updateCachedUserBanState({
    required String userId,
    String? resolvedId,
    String? resolvedUid,
    String? username,
    required bool isBanned,
  }) {
    final cleanId = userId.trim();
    final uuidId = cleanId.isNotEmpty ? toUuid(cleanId) : '';
    final cleanUsername = (username ?? '').trim().replaceAll('@', '').toLowerCase();

    for (final row in _cachedUsers) {
      final rId = (row['id'] ?? '').toString().trim();
      final rUid = (row['uid'] ?? '').toString().trim();
      final rUser = (row['username'] ?? '').toString().trim().toLowerCase();

      final matchesId = (cleanId.isNotEmpty && (rId == cleanId || rUid == cleanId || rId == uuidId)) ||
          (resolvedId != null && resolvedId.isNotEmpty && (rId == resolvedId || rUid == resolvedId)) ||
          (resolvedUid != null && resolvedUid.isNotEmpty && (rId == resolvedUid || rUid == resolvedUid)) ||
          (cleanUsername.isNotEmpty && rUser == cleanUsername);

      if (matchesId) {
        row['is_banned'] = isBanned;
        row['isBanned'] = isBanned;
      }
    }
  }

  static void updateCachedUserVerifiedState({
    required String userId,
    String? resolvedId,
    String? resolvedUid,
    String? username,
    required bool isVerified,
    String? blueTickStatus,
    String? verificationStatus,
  }) {
    final cleanId = userId.trim();
    final uuidId = cleanId.isNotEmpty ? toUuid(cleanId) : '';
    final cleanUsername =
        (username ?? '').trim().replaceAll('@', '').toLowerCase();
    final nextBlueStatus =
        blueTickStatus ?? (isVerified ? 'approved' : 'none');
    final nextVerificationStatus =
        verificationStatus ?? (isVerified ? 'verified' : 'none');

    for (final row in _cachedUsers) {
      final rId = (row['id'] ?? '').toString().trim();
      final rUid = (row['uid'] ?? '').toString().trim();
      final rUser = (row['username'] ?? '').toString().trim().toLowerCase();

      final matchesId = (cleanId.isNotEmpty &&
              (rId == cleanId || rUid == cleanId || rId == uuidId)) ||
          (resolvedId != null &&
              resolvedId.isNotEmpty &&
              (rId == resolvedId || rUid == resolvedId)) ||
          (resolvedUid != null &&
              resolvedUid.isNotEmpty &&
              (rId == resolvedUid || rUid == resolvedUid)) ||
          (cleanUsername.isNotEmpty && rUser == cleanUsername);

      if (matchesId) {
        row['is_verified'] = isVerified;
        row['isVerified'] = isVerified;
        row['verified_badge'] = isVerified;
        row['verifiedBadge'] = isVerified;
        row['is_blue_tick_verified'] = isVerified;
        row['isBlueTickVerified'] = isVerified;
        row['is_verified_blue'] = isVerified;
        row['blue_tick_status'] = nextBlueStatus;
        row['blueTickStatus'] = nextBlueStatus;
        row['verification_status'] = nextVerificationStatus;
        row['verificationStatus'] = nextVerificationStatus;
      }
    }
  }

  static Future<bool> _setUserBanStatus({
    required String userId,
    required bool isBanned,
    String? adminId,
    String? reason,
    String? username,
  }) async {
    lastBanError = null;
    final cleanId = userId.trim();
    final cleanUsername = (username ?? '').trim().replaceAll('@', '');
    final uuidId = cleanId.isNotEmpty ? toUuid(cleanId) : '';
    final nowIso = DateTime.now().toIso8601String();

    String? targetId;
    String? targetUid;

    // 1. Locate the exact user row so we know its real primary key `id` and `uid`
    try {
      Map<String, dynamic>? row;
      if (cleanId.isNotEmpty) {
        try {
          row = await client
              .from('users')
              .select('id, uid, username')
              .or('id.eq.$cleanId,uid.eq.$cleanId')
              .limit(1)
              .maybeSingle();
        } catch (_) {}

        if (row == null && uuidId.isNotEmpty && uuidId != cleanId) {
          try {
            row = await client
                .from('users')
                .select('id, uid, username')
                .or('id.eq.$uuidId,uid.eq.$uuidId')
                .limit(1)
                .maybeSingle();
          } catch (_) {}
        }
      }

      if (row == null && cleanUsername.isNotEmpty) {
        try {
          row = await client
              .from('users')
              .select('id, uid, username')
              .ilike('username', cleanUsername)
              .limit(1)
              .maybeSingle();
        } catch (_) {}
      }

      if (row != null) {
        final rawId = (row['id'] ?? '').toString().trim();
        final rawUid = (row['uid'] ?? '').toString().trim();
        if (rawId.isNotEmpty) targetId = rawId;
        if (rawUid.isNotEmpty) targetUid = rawUid;
      }
    } catch (e) {
      debugPrint('User lookup before ban update warning: $e');
    }

    // Build candidate column/value pairs to match the user row reliably
    final List<MapEntry<String, String>> matchTargets = [];
    if (targetId != null && targetId.isNotEmpty) {
      matchTargets.add(MapEntry('id', targetId));
    }
    if (targetUid != null && targetUid.isNotEmpty) {
      matchTargets.add(MapEntry('uid', targetUid));
      if (targetId == null) {
        matchTargets.add(MapEntry('id', targetUid));
      }
    }
    if (cleanId.isNotEmpty) {
      if (!matchTargets.any((e) => e.key == 'id' && e.value == cleanId)) {
        matchTargets.add(MapEntry('id', cleanId));
      }
      if (!matchTargets.any((e) => e.key == 'uid' && e.value == cleanId)) {
        matchTargets.add(MapEntry('uid', cleanId));
      }
      if (uuidId.isNotEmpty && uuidId != cleanId) {
        if (!matchTargets.any((e) => e.key == 'id' && e.value == uuidId)) {
          matchTargets.add(MapEntry('id', uuidId));
        }
      }
    }
    if (cleanUsername.isNotEmpty) {
      matchTargets.add(MapEntry('username', cleanUsername));
    }

    if (matchTargets.isEmpty) {
      lastBanError = 'User ID is missing';
      return false;
    }

    // 2. Perform core ban status update with ONLY core column (`is_banned`, fallback `isBanned`)
    // Avoid bundling non-existent optional columns in the core PATCH request.
    final List<Map<String, dynamic>> corePayloads = [
      {'is_banned': isBanned},
      {'isBanned': isBanned},
    ];

    bool updated = false;
    String? lastErr;

    for (final payload in corePayloads) {
      if (updated) break;
      for (final target in matchTargets) {
        try {
          final List<dynamic> res = await client
              .from('users')
              .update(payload)
              .eq(target.key, target.value)
              .select('id');
          if (res.isNotEmpty) {
            updated = true;
            break;
          }
        } catch (e) {
          lastErr = e.toString();
        }

        // Fallback via direct REST PATCH in case `.select('id')` is restricted by RLS
        try {
          final uri = Uri.parse(
            '$supabaseUrl/rest/v1/users?${target.key}=eq.${Uri.encodeQueryComponent(target.value)}',
          );
          final response = await http.patch(
            uri,
            headers: {
              ..._headers,
              'Content-Type': 'application/json',
              'Prefer': 'return=representation',
            },
            body: jsonEncode(payload),
          );
          if (response.statusCode == 200 || response.statusCode == 204) {
            final body = response.body.trim();
            if (body.isEmpty || body != '[]') {
              updated = true;
              break;
            }
          } else {
            lastErr = 'HTTP ${response.statusCode}: ${response.body}';
          }
        } catch (e) {
          lastErr = e.toString();
        }
      }
    }

    if (!updated) {
      lastBanError = lastErr ?? 'Could not match or update user record';
      debugPrint('banUser/unbanUser failed: $lastBanError');
      return false;
    }

    // 3. Best-effort update for optional audit columns (ignored if columns do not exist in schema)
    final primaryTarget = matchTargets.first;
    final Map<String, dynamic> optionalColumns = {
      'updated_at': nowIso,
      'isBanned': isBanned,
      'banned_at': isBanned ? nowIso : null,
      'banned_by': isBanned ? (adminId?.isNotEmpty == true ? adminId : null) : null,
      'banned_reason': isBanned ? reason : null,
    };

    for (final entry in optionalColumns.entries) {
      try {
        await client
            .from('users')
            .update({entry.key: entry.value})
            .eq(primaryTarget.key, primaryTarget.value);
      } catch (_) {}
    }

    // 4. Immediately update in-memory cached users so UI reflects the change right away
    _updateCachedUserBanState(
      userId: cleanId,
      resolvedId: targetId,
      resolvedUid: targetUid,
      username: cleanUsername,
      isBanned: isBanned,
    );

    return true;
  }

  static Future<bool> approveBlueTick(String userId) async {
    final ok = await update('users', {
      'is_blue_tick_verified': true,
      'blue_tick_status': 'approved',
      'is_verified_blue': true,
      'is_verified': true,
      'verification_status': 'verified',
      'updated_at': DateTime.now().toIso8601String(),
    }, 'id', userId);
    if (ok) {
      try {
        await client
            .from('users')
            .update({'verified_badge': true})
            .eq('id', userId);
      } catch (_) {}
      updateCachedUserVerifiedState(
        userId: userId,
        resolvedId: userId,
        isVerified: true,
        blueTickStatus: 'approved',
        verificationStatus: 'verified',
      );
    }
    return ok;
  }

  static Future<bool> rejectBlueTick(String userId) async {
    final ok = await update('users', {
      'is_blue_tick_verified': false,
      'blue_tick_status': 'rejected',
      'is_verified_blue': false,
      'is_verified': false,
      'verification_status': 'rejected',
      'updated_at': DateTime.now().toIso8601String(),
    }, 'id', userId);
    if (ok) {
      try {
        await client
            .from('users')
            .update({'verified_badge': false})
            .eq('id', userId);
      } catch (_) {}
      updateCachedUserVerifiedState(
        userId: userId,
        resolvedId: userId,
        isVerified: false,
        blueTickStatus: 'rejected',
        verificationStatus: 'rejected',
      );
    }
    return ok;
  }

  static Future<bool> approveRank({
    required String userId,
    required String rank,
    required String gameName,
    required String adminName,
  }) async {
    return await update('users', {
      'rank': rank,
      'tier': rank,
      'selected_game': gameName,
      'selected_rank': rank,
      'is_rank_verified': true,
      'rank_status': 'Verified',
      'rank_verified_by': adminName,
      'rank_reject_reason': '',
      'updated_at': DateTime.now().toIso8601String(),
    }, 'id', userId);
  }

  static Future<bool> rejectRank({
    required String userId,
    required String reason,
    required String adminName,
  }) async {
    return await update('users', {
      'is_rank_verified': false,
      'rank_status': 'Rejected',
      'rank_reject_reason': reason,
      'rank_verified_by': adminName,
      'updated_at': DateTime.now().toIso8601String(),
    }, 'id', userId);
  }

  static Future<bool> deletePost(String postId) async {
    return await delete('posts', 'id', postId);
  }

  static Future<List<Map<String, dynamic>>> fetchUsersWithWalletBalances({
    int limit = 200,
  }) async {
    final List<Map<String, dynamic>> usersList = [];
    final Map<String, int> walletBalanceByUid = {};

    try {
      final results = await Future.wait<dynamic>([
        client
            .from('users')
            .select()
            .order('created_at', ascending: false)
            .limit(limit)
            .timeout(const Duration(seconds: 6)),
        client
            .from('coin_wallets')
            .select('user_id, g_coins, coins')
            .limit(limit * 2)
            .timeout(const Duration(seconds: 6))
            .catchError((_) => <dynamic>[]),
      ]);

      final dynamic rawUsers = results[0];
      final dynamic rawWallets = results[1];

      if (rawWallets is List) {
        for (final w in rawWallets) {
          if (w is! Map) continue;
          final String wUid = (w['user_id'] ?? '').toString().trim();
          if (wUid.isEmpty) continue;
          final int gVal = (w['g_coins'] as num?)?.toInt() ?? 0;
          final int cVal = (w['coins'] as num?)?.toInt() ?? 0;
          final int bal = gVal >= cVal ? gVal : cVal;
          walletBalanceByUid[wUid] = bal;
          walletBalanceByUid[wUid.toLowerCase()] = bal;
        }
      }

      if (rawUsers is List) {
        for (final item in rawUsers) {
          if (item is! Map) continue;
          final map = Map<String, dynamic>.from(item);
          final String docId = (map['id'] ?? '').toString().trim();
          final String altUid = (map['uid'] ?? '').toString().trim();
          final String uuidDoc = docId.isNotEmpty ? toUuid(docId) : '';
          final String uuidAlt = altUid.isNotEmpty ? toUuid(altUid) : '';

          int? resolvedWallet;
          for (final key in [
            docId,
            docId.toLowerCase(),
            altUid,
            altUid.toLowerCase(),
            uuidDoc,
            uuidAlt,
          ]) {
            if (key.isNotEmpty && walletBalanceByUid.containsKey(key)) {
              resolvedWallet = walletBalanceByUid[key];
              break;
            }
          }

          if (resolvedWallet != null) {
            map['coins'] = resolvedWallet;
            map['g_coins'] = resolvedWallet;
          } else {
            final int uCoins = (map['coins'] as num?)?.toInt() ??
                (map['g_coins'] as num?)?.toInt() ??
                0;
            map['coins'] = uCoins;
            map['g_coins'] = uCoins;
          }
          usersList.add(map);
        }
      }

      if (usersList.isNotEmpty) {
        _cachedUsers = usersList;
        _markCacheFresh('users');
      }
    } catch (e) {
      debugPrint('fetchUsersWithWalletBalances error: $e');
      if (_cachedUsers.isNotEmpty) {
        return List<Map<String, dynamic>>.from(_cachedUsers);
      }
      rethrow;
    }

    return usersList;
  }

  static Future<Map<String, dynamic>> adminAdjustUserCoins({
    required String userId,
    required int delta,
    required String adminId,
    String? adminEmail,
    String? reason,
  }) async {
    final String cleanUid = userId.trim();
    if (cleanUid.isEmpty) {
      return {
        'ok': false,
        'error': 'Invalid user ID.',
      };
    }
    if (delta == 0) {
      return {
        'ok': false,
        'error': 'Coin amount must be greater than zero.',
      };
    }

    final RegExp uuidPattern = RegExp(
      r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
    );
    final bool isCleanUuid = uuidPattern.hasMatch(cleanUid);
    final String uuidUid = toUuid(cleanUid);
    final String nowIso = DateTime.now().toUtc().toIso8601String();

    try {
      // 1. Resolve target user row (`users`)
      Map<String, dynamic>? userRow;
      String? userLookupError;
      try {
        if (isCleanUuid) {
          userRow = await client
              .from('users')
              .select('id, uid, coins')
              .eq('id', cleanUid)
              .limit(1)
              .maybeSingle();
        }
        userRow ??= await client
            .from('users')
            .select('id, uid, coins')
            .eq('uid', cleanUid)
            .limit(1)
            .maybeSingle();
      } catch (e) {
        userLookupError = e.toString();
      }

      final String resolvedUserRowId = (userRow?['id'] ?? '').toString().trim();
      final String resolvedUserRowUid = (userRow?['uid'] ?? '').toString().trim();
      final int userTableCoins = (userRow?['coins'] as num?)?.toInt() ?? 0;

      final List<String> candidateWalletIds = <String>[
        cleanUid,
        if (resolvedUserRowId.isNotEmpty && resolvedUserRowId != cleanUid)
          resolvedUserRowId,
        if (resolvedUserRowUid.isNotEmpty &&
            resolvedUserRowUid != cleanUid &&
            resolvedUserRowUid != resolvedUserRowId)
          resolvedUserRowUid,
        if (uuidUid != cleanUid &&
            uuidUid != resolvedUserRowId &&
            uuidUid != resolvedUserRowUid)
          uuidUid,
      ];

      // 2. Resolve authoritative `coin_wallets` row
      Map<String, dynamic>? walletRow;
      String matchedWalletUserId = cleanUid;
      for (final cid in candidateWalletIds) {
        try {
          final row = await client
              .from('coin_wallets')
              .select()
              .eq('user_id', cid)
              .limit(1)
              .maybeSingle();
          if (row != null) {
            walletRow = Map<String, dynamic>.from(row);
            matchedWalletUserId = (row['user_id'] ?? cid).toString().trim();
            break;
          }
        } catch (_) {}
      }

      int walletBalance = 0;
      int escrowCoins = 0;
      int lifetimeEarned = 0;
      int lifetimeSpent = 0;
      int trustScore = 100;
      if (walletRow != null) {
        final int gVal = (walletRow['g_coins'] as num?)?.toInt() ?? 0;
        final int cVal = (walletRow['coins'] as num?)?.toInt() ?? 0;
        walletBalance = gVal > 0 ? gVal : (cVal > 0 ? cVal : 0);
        if (gVal != cVal) {
          walletBalance = gVal >= cVal ? gVal : cVal;
        }
        escrowCoins = (walletRow['escrow_coins'] as num?)?.toInt() ?? 0;
        lifetimeEarned = (walletRow['lifetime_earned'] as num?)?.toInt() ?? 0;
        lifetimeSpent = (walletRow['lifetime_spent'] as num?)?.toInt() ?? 0;
        trustScore = (walletRow['trust_score'] as num?)?.toInt() ?? 100;
      }

      // 3. Check `coin_transactions` ledger sum (matches WalletRepository reconciliation)
      int ledgerRowCount = 0;
      int ledgerEarned = 0;
      int ledgerSpent = 0;
      int? ledgerBalance;
      try {
        final String orFilter = candidateWalletIds
            .map((id) => 'user_id.eq.$id')
            .join(',');
        final dynamic txRows = await client
            .from('coin_transactions')
            .select('amount')
            .or(orFilter);
        if (txRows is List && txRows.isNotEmpty) {
          ledgerRowCount = txRows.length;
          for (final r in txRows) {
            if (r is! Map) continue;
            final int amt = (r['amount'] as num?)?.toInt() ?? 0;
            if (amt > 0) {
              ledgerEarned += amt;
            } else if (amt < 0) {
              ledgerSpent += amt.abs();
            }
          }
          if (ledgerEarned > 0 || ledgerSpent > 0) {
            ledgerBalance = (ledgerEarned - ledgerSpent).clamp(0, 999999999);
          }
        }
      } catch (_) {}

      int currentCoins;
      if (walletRow != null) {
        currentCoins = walletBalance;
        if (ledgerBalance != null &&
            ledgerBalance > 0 &&
            currentCoins != ledgerBalance) {
          currentCoins = ledgerBalance;
          if (ledgerEarned > lifetimeEarned) lifetimeEarned = ledgerEarned;
          if (ledgerSpent > lifetimeSpent) lifetimeSpent = ledgerSpent;
        }
      } else if (ledgerBalance != null) {
        currentCoins = ledgerBalance;
        lifetimeEarned = ledgerEarned;
        lifetimeSpent = ledgerSpent;
      } else {
        currentCoins = userTableCoins;
        lifetimeEarned = userTableCoins;
      }

      if (delta < 0 && currentCoins <= 0) {
        return {
          'ok': false,
          'previousBalance': 0,
          'newBalance': 0,
          'error': 'User already has 0 G-Coins — nothing to deduct.',
        };
      }

      final int newTotal = (currentCoins + delta).clamp(0, 999999999);
      final int effectiveDelta = newTotal - currentCoins;
      if (effectiveDelta == 0) {
        return {
          'ok': false,
          'previousBalance': currentCoins,
          'newBalance': currentCoins,
          'error': 'No balance change to apply.',
        };
      }

      final int newLifetimeEarned = effectiveDelta > 0
          ? (lifetimeEarned + effectiveDelta)
          : (lifetimeEarned >= newTotal ? lifetimeEarned : newTotal);
      final int newLifetimeSpent = effectiveDelta < 0
          ? (lifetimeSpent + effectiveDelta.abs())
          : lifetimeSpent;

      // 4. Verified write to `public.coin_wallets`
      bool walletUpdated = false;
      String? walletError;
      final String targetWalletUid = matchedWalletUserId.isNotEmpty
          ? matchedWalletUserId
          : (resolvedUserRowId.isNotEmpty ? resolvedUserRowId : cleanUid);

      final Map<String, dynamic> fullWalletPayload = {
        'g_coins': newTotal,
        'coins': newTotal,
        'escrow_coins': escrowCoins,
        'lifetime_earned': newLifetimeEarned,
        'lifetime_spent': newLifetimeSpent,
        'trust_score': trustScore,
        'updated_at': nowIso,
      };
      final Map<String, dynamic> coreWalletPayload = {
        'g_coins': newTotal,
        'coins': newTotal,
        'lifetime_earned': newLifetimeEarned,
        'lifetime_spent': newLifetimeSpent,
      };

      if (walletRow != null) {
        try {
          final List<dynamic> updated = await client
              .from('coin_wallets')
              .update(fullWalletPayload)
              .eq('user_id', targetWalletUid)
              .select('user_id, g_coins, coins');
          if (updated.isNotEmpty) {
            walletUpdated = true;
          }
        } catch (e) {
          walletError = e.toString();
          try {
            final List<dynamic> updatedMin = await client
                .from('coin_wallets')
                .update(coreWalletPayload)
                .eq('user_id', targetWalletUid)
                .select('user_id, g_coins, coins');
            if (updatedMin.isNotEmpty) {
              walletUpdated = true;
              walletError = null;
            }
          } catch (e2) {
            walletError = e2.toString();
          }
        }
      }

      if (!walletUpdated) {
        try {
          final List<dynamic> upserted = await client
              .from('coin_wallets')
              .upsert(
                {
                  'user_id': targetWalletUid,
                  ...fullWalletPayload,
                },
                onConflict: 'user_id',
              )
              .select('user_id, g_coins, coins');
          if (upserted.isNotEmpty) {
            walletUpdated = true;
            walletError = null;
          }
        } catch (e) {
          walletError = e.toString();
          try {
            final List<dynamic> upsertedMin = await client
                .from('coin_wallets')
                .upsert(
                  {
                    'user_id': targetWalletUid,
                    ...coreWalletPayload,
                  },
                  onConflict: 'user_id',
                )
                .select('user_id, g_coins, coins');
            if (upsertedMin.isNotEmpty) {
              walletUpdated = true;
              walletError = null;
            }
          } catch (e2) {
            walletError = e2.toString();
          }
        }
      }

      // 5. Verified write to `public.users`
      bool usersUpdated = false;
      String? usersError;
      final String targetUsersId =
          resolvedUserRowId.isNotEmpty ? resolvedUserRowId : cleanUid;
      final bool isTargetUsersUuid = uuidPattern.hasMatch(targetUsersId);

      Future<bool> tryUpdateUsers(Map<String, dynamic> payload) async {
        if (isTargetUsersUuid) {
          final List<dynamic> rows = await client
              .from('users')
              .update(payload)
              .eq('id', targetUsersId)
              .select('id, coins');
          if (rows.isNotEmpty) return true;
        }
        if (resolvedUserRowUid.isNotEmpty) {
          final List<dynamic> rows = await client
              .from('users')
              .update(payload)
              .eq('uid', resolvedUserRowUid)
              .select('id, coins');
          if (rows.isNotEmpty) return true;
        }
        if (!isTargetUsersUuid) {
          final List<dynamic> rows = await client
              .from('users')
              .update(payload)
              .eq('uid', targetUsersId)
              .select('id, coins');
          if (rows.isNotEmpty) return true;
        }
        return false;
      }

      try {
        usersUpdated = await tryUpdateUsers({
          'coins': newTotal,
          'updated_at': nowIso,
        });
      } catch (e) {
        usersError = e.toString();
        try {
          usersUpdated = await tryUpdateUsers({'coins': newTotal});
          if (usersUpdated) usersError = null;
        } catch (e2) {
          usersError = e2.toString();
        }
      }

      // Best-effort sync of optional `users.g_coins` column
      if (usersUpdated) {
        try {
          await tryUpdateUsers({'g_coins': newTotal});
        } catch (_) {}
      }

      // 6. Verified ledger write to `public.coin_transactions`
      bool ledgerRecorded = false;
      String? ledgerError;
      if (walletUpdated || usersUpdated) {
        final String ledgerUid = targetWalletUid;
        final String txType =
            effectiveDelta >= 0 ? 'admin_grant' : 'admin_deduct';
        final String txTitle = effectiveDelta >= 0
            ? 'Admin Coins Added'
            : 'Admin Coins Deducted';
        final String txDesc = (reason != null && reason.trim().isNotEmpty)
            ? reason.trim()
            : (effectiveDelta >= 0
                ? 'Admin added ${effectiveDelta.abs()} G-Coins'
                : 'Admin deducted ${effectiveDelta.abs()} G-Coins');

        // Ensure ledger sum matches `currentCoins` before appending the delta so
        // WalletRepository ledger reconciliation never drifts from `newTotal`.
        final int currentLedgerNet = ledgerRowCount > 0 ? (ledgerBalance ?? 0) : 0;
        final int ledgerDrift = currentCoins - currentLedgerNet;
        if (ledgerDrift != 0 && (ledgerRowCount == 0 ? currentCoins > 0 : true)) {
          try {
            await client.from('coin_transactions').insert({
              'user_id': ledgerUid,
              'type': 'wallet_sync',
              'amount': ledgerDrift,
              'status': 'completed',
              'title': 'Wallet Balance Sync',
              'description': 'Opening balance sync before admin adjustment',
              'balance_after': currentCoins,
              'created_at': DateTime.now()
                  .toUtc()
                  .subtract(const Duration(milliseconds: 500))
                  .toIso8601String(),
            });
          } catch (_) {
            try {
              await client.from('coin_transactions').insert({
                'user_id': ledgerUid,
                'type': 'wallet_sync',
                'amount': ledgerDrift,
                'description': 'Opening balance sync before admin adjustment',
                'balance_after': currentCoins,
                'created_at': DateTime.now()
                    .toUtc()
                    .subtract(const Duration(milliseconds: 500))
                    .toIso8601String(),
              });
            } catch (_) {}
          }
        }

        final Map<String, dynamic> fullTx = {
          'user_id': ledgerUid,
          'type': txType,
          'amount': effectiveDelta,
          'status': 'completed',
          'title': txTitle,
          'description': txDesc,
          'balance_after': newTotal,
          if (adminId.trim().isNotEmpty) 'reference_id': 'admin_${adminId.trim()}',
          'created_at': nowIso,
        };

        try {
          final List<dynamic> inserted = await client
              .from('coin_transactions')
              .insert(fullTx)
              .select('id');
          if (inserted.isNotEmpty) ledgerRecorded = true;
        } catch (e) {
          ledgerError = e.toString();
          try {
            final List<dynamic> insertedFallback = await client
                .from('coin_transactions')
                .insert({
                  'user_id': ledgerUid,
                  'type': txType,
                  'amount': effectiveDelta,
                  'description': txDesc,
                  'balance_after': newTotal,
                  'created_at': nowIso,
                })
                .select('id');
            if (insertedFallback.isNotEmpty) {
              ledgerRecorded = true;
              ledgerError = null;
            }
          } catch (e2) {
            ledgerError = e2.toString();
            try {
              final List<dynamic> insertedMinimal = await client
                  .from('coin_transactions')
                  .insert({
                    'user_id': ledgerUid,
                    'type': txType,
                    'amount': effectiveDelta,
                    'description': txDesc,
                    'created_at': nowIso,
                  })
                  .select('id');
              if (insertedMinimal.isNotEmpty) {
                ledgerRecorded = true;
                ledgerError = null;
              }
            } catch (e3) {
              ledgerError = e3.toString();
            }
          }
        }

        // Best-effort mirror to legacy `transactions` table
        try {
          await client.from('transactions').insert(fullTx);
        } catch (_) {}
      }

      // 7. Never report success if wallet & ledger failed to persist
      final bool succeeded =
          walletUpdated || (usersUpdated && ledgerRecorded);
      if (!succeeded) {
        final List<String> details = <String>[
          if (walletError != null && walletError.isNotEmpty)
            'coin_wallets: $walletError',
          if (usersError != null && usersError.isNotEmpty)
            'users: $usersError',
          if (ledgerError != null && ledgerError.isNotEmpty)
            'coin_transactions: $ledgerError',
          if (userLookupError != null && userLookupError.isNotEmpty)
            'lookup: $userLookupError',
        ];
        final String errMsg = details.isNotEmpty
            ? 'Failed to update coins (${details.join(' | ')})'
            : 'Coin update was blocked or matched 0 records. Check Supabase RLS permissions for coin_wallets and users.';
        return {
          'ok': false,
          'previousBalance': currentCoins,
          'newBalance': currentCoins,
          'walletUpdated': walletUpdated,
          'usersUpdated': usersUpdated,
          'ledgerRecorded': ledgerRecorded,
          'error': errMsg,
        };
      }

      // 8. Update in-memory user cache immediately & invalidate TTL
      for (int i = 0; i < _cachedUsers.length; i++) {
        final row = _cachedUsers[i];
        final String rId = (row['id'] ?? '').toString().trim();
        final String rUid = (row['uid'] ?? '').toString().trim();
        if (rId == cleanUid ||
            rUid == cleanUid ||
            (resolvedUserRowId.isNotEmpty && rId == resolvedUserRowId) ||
            (resolvedUserRowUid.isNotEmpty && rUid == resolvedUserRowUid)) {
          final updatedRow = Map<String, dynamic>.from(row);
          updatedRow['coins'] = newTotal;
          updatedRow['g_coins'] = newTotal;
          _cachedUsers[i] = updatedRow;
        }
      }
      _cacheTimestamps.remove('users');

      return {
        'ok': true,
        'previousBalance': currentCoins,
        'newBalance': newTotal,
        'effectiveDelta': effectiveDelta,
        'walletUpdated': walletUpdated,
        'usersUpdated': usersUpdated,
        'ledgerRecorded': ledgerRecorded,
        if (walletError != null || usersError != null || ledgerError != null)
          'warning': [
            if (walletError != null) 'wallet: $walletError',
            if (usersError != null) 'users: $usersError',
            if (ledgerError != null) 'ledger: $ledgerError',
          ].join(' | '),
      };
    } catch (e) {
      debugPrint('adminAdjustUserCoins error: $e');
      return {
        'ok': false,
        'error': 'Failed to update coins: $e',
      };
    }
  }

  static Future<bool> awardCoins({
    required String userId,
    required int amount,
    required String adminId,
    String? adminEmail,
  }) async {
    final res = await adminAdjustUserCoins(
      userId: userId,
      delta: amount,
      adminId: adminId,
      adminEmail: adminEmail,
      reason: amount >= 0
          ? 'admin_awarded_coins_desc'.tr(args: ['$amount'])
          : 'Admin deducted ${amount.abs()} G-Coins',
    );
    return res['ok'] == true;
  }

  static Future<List<Map<String, dynamic>>> getPendingProofs() async {
    return await query(
      'active_matches',
      filters: {'status': 'eq.under_review'},
      order: 'created_at.desc',
      limit: 50,
    );
  }

  static Future<bool> approveProof({
    required String matchId,
    required String winnerTeamId,
  }) async {
    return await update('active_matches', {
      'proof_status': 'accepted',
      'status': 'completed',
      'winner_team_id': winnerTeamId,
    }, 'id', matchId);
  }

  static Future<bool> rejectProof({
    required String matchId,
    required String reason,
  }) async {
    return await update('active_matches', {
      'status': 'rejected',
      'proof_status': 'rejected',
      'admin_note': reason,
    }, 'id', matchId);
  }

  static const String _persistentDeletedProofHistoryKeysPrefsKey =
      'persistent_deleted_proof_history_keys_v1';
  static final Set<String> _deletedProofHistoryLogKeys = <String>{};
  static bool _deletedProofHistoryKeysLoaded = false;
  static final StreamController<List<Map<String, dynamic>>>
      _proofHistoryUpdateController =
      StreamController<List<Map<String, dynamic>>>.broadcast();

  static Future<void> _ensureDeletedProofHistoryKeysLoaded() async {
    if (_deletedProofHistoryKeysLoaded) return;
    _deletedProofHistoryKeysLoaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved =
          prefs.getStringList(_persistentDeletedProofHistoryKeysPrefsKey);
      if (saved != null) {
        _deletedProofHistoryLogKeys.addAll(saved);
      }
    } catch (_) {}
  }

  static Future<void> _persistDeletedProofHistoryKeys() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(
        _persistentDeletedProofHistoryKeysPrefsKey,
        _deletedProofHistoryLogKeys.take(1500).toList(),
      );
    } catch (_) {}
  }

  static List<String> _extractProofHistoryIdentityKeys(
    Map<String, dynamic> log,
  ) {
    final List<String> keys = <String>[];
    final String id = (log['id'] ?? '').toString().trim();
    if (id.isNotEmpty && id.toLowerCase() != 'null') {
      keys.add('id:$id');
    }
    final String user =
        (log['username'] ?? log['gamer_name'] ?? log['user_id'] ?? '')
            .toString()
            .trim()
            .toLowerCase();
    final String created = (log['created_at'] ?? '').toString().trim();
    final String proofType =
        (log['proof_type'] ?? log['type'] ?? '').toString().trim().toLowerCase();
    final String proofUrl = (log['proof_url'] ??
            log['screenshot_url'] ??
            log['image_url'] ??
            log['proof_image_url'] ??
            '')
        .toString()
        .trim();
    if (created.isNotEmpty) {
      keys.add('u:$user|t:$created');
      final DateTime? dt = parseTimestampToLocal(created);
      if (dt != null) {
        keys.add('u:$user|ms:${dt.toUtc().millisecondsSinceEpoch}');
      }
    }
    if (proofUrl.isNotEmpty && proofUrl.toLowerCase() != 'null') {
      keys.add('url:$proofUrl|t:$created');
    }
    if (keys.isEmpty) {
      keys.add('u:$user|p:$proofType');
    }
    return keys;
  }

  static String proofHistoryLogKey(Map<String, dynamic> log) {
    final List<String> keys = _extractProofHistoryIdentityKeys(log);
    return keys.first;
  }

  static bool isProofHistoryLogDeleted(Map<String, dynamic> log) {
    for (final k in _extractProofHistoryIdentityKeys(log)) {
      if (_deletedProofHistoryLogKeys.contains(k)) return true;
    }
    return false;
  }

  /// Parses any timestamp value from Supabase/cache into local DateTime,
  /// treating timestamps without a timezone suffix as UTC so there is never a ~3-hour offset.
  static DateTime? parseTimestampToLocal(dynamic raw) {
    if (raw == null) return null;
    if (raw is DateTime) return raw.toLocal();
    if (raw is int) {
      return DateTime.fromMillisecondsSinceEpoch(raw, isUtc: true).toLocal();
    }
    final String str = raw.toString().trim();
    if (str.isEmpty || str.toLowerCase() == 'null') return null;
    final bool hasTz = str.endsWith('Z') ||
        str.endsWith('z') ||
        RegExp(r'[+-]\d{2}(:?\d{2})?$').hasMatch(str);
    final String normalized =
        hasTz ? str : '${str.replaceFirst(' ', 'T')}Z';
    final DateTime? parsed =
        DateTime.tryParse(normalized) ?? DateTime.tryParse(str);
    return parsed?.toLocal();
  }

  /// Extracts and formats the submission date & time from a proof or claim record.
  static String formatSubmissionDateTime(
    Map<String, dynamic> row, {
    List<String> keys = const [
      'submitted_at',
      'win_proof_submitted_at',
      'proof_submitted_at',
      'redeemed_at',
      'claimed_at',
      'updated_at',
      'created_at',
    ],
    String fallback = 'Just now',
  }) {
    for (final k in keys) {
      final dt = parseTimestampToLocal(row[k]);
      if (dt != null) {
        const months = [
          'Jan',
          'Feb',
          'Mar',
          'Apr',
          'May',
          'Jun',
          'Jul',
          'Aug',
          'Sep',
          'Oct',
          'Nov',
          'Dec',
        ];
        final String day = dt.day.toString().padLeft(2, '0');
        final String month = months[(dt.month - 1).clamp(0, 11)];
        final int year = dt.year;
        final int hour12 = dt.hour % 12 == 0 ? 12 : dt.hour % 12;
        final String hStr = hour12.toString().padLeft(2, '0');
        final String mStr = dt.minute.toString().padLeft(2, '0');
        final String amPm = dt.hour >= 12 ? 'PM' : 'AM';
        return '$day $month $year • $hStr:$mStr $amPm';
      }
    }
    return fallback;
  }

  /// Returns true when a row in `active_matches` is an actual Team vs Team match
  /// (excluding tournament win history logs like `tourn_win_<id>`).
  static bool isRealTeamMatchRow(Map<String, dynamic> m) {
    final String id =
        (m['id'] ?? m['match_id'] ?? '').toString().trim().toLowerCase();
    if (id.isEmpty || id.startsWith('tourn_win_') || id.startsWith('tourn_')) {
      return false;
    }
    final String matchType =
        (m['match_type'] ?? m['type'] ?? '').toString().trim().toLowerCase();
    if (matchType == 'tournament' || matchType == 'tournament_win') {
      return false;
    }
    final String mode = (m['mode'] ?? '').toString().trim().toLowerCase();
    if (mode.contains('tournament')) {
      return false;
    }
    return true;
  }

  static Future<void> logProofHistory({
    required String username,
    required String proofType,
    required String status,
    String adminName = 'Admin',
    String? proofUrl,
    String? tournamentId,
    String? rejectionReason,
  }) async {
    try {
      await _ensureDeletedProofHistoryKeysLoaded();
      final payload = <String, dynamic>{
        'username': username.trim().isNotEmpty ? username.trim() : 'User',
        'proof_type': proofType.trim().isNotEmpty ? proofType.trim() : 'Match Proof',
        'status': status.toLowerCase().contains('reject') ? 'rejected' : 'approved',
        'admin_name': adminName.trim().isNotEmpty ? adminName.trim() : 'Admin',
        'created_at': DateTime.now().toUtc().toIso8601String(),
      };
      if (proofUrl != null && proofUrl.isNotEmpty) {
        payload['proof_url'] = proofUrl;
      }
      if (tournamentId != null && tournamentId.isNotEmpty) {
        payload['tournament_id'] = tournamentId;
      }
      final String cleanReason = (rejectionReason ?? '').trim();
      final payloadWithReason = <String, dynamic>{
        ...payload,
        if (cleanReason.isNotEmpty) 'rejection_reason': cleanReason,
      };
      dynamic insertResult;
      try {
        insertResult = await client
            .from('proof_history')
            .insert(payloadWithReason)
            .select();
      } catch (_) {
        // Fallback if `proof_history` does not have a `rejection_reason` column
        insertResult = await client
            .from('proof_history')
            .insert(payload)
            .select();
      }
      if (insertResult is List && insertResult.isNotEmpty) {
        _cachedProofHistory.insert(0, Map<String, dynamic>.from(insertResult.first));
      } else {
        _cachedProofHistory.insert(0, payloadWithReason);
      }
      if (!_proofHistoryUpdateController.isClosed) {
        _proofHistoryUpdateController.add(
          List<Map<String, dynamic>>.from(_cachedProofHistory),
        );
      }
    } catch (e) {
      debugPrint('[SupabaseService] logProofHistory error: $e');
    }
  }

  static Future<List<Map<String, dynamic>>> getProofHistoryLogs({int limit = 40}) async {
    await _ensureDeletedProofHistoryKeysLoaded();
    try {
      final res = await client
          .from('proof_history')
          .select()
          .order('created_at', ascending: false)
          .limit(limit);
      if (res is List) {
        _cachedProofHistory = res
            .map((r) => Map<String, dynamic>.from(r))
            .where((r) => !isProofHistoryLogDeleted(r))
            .toList();
        _markCacheFresh('proof_history');
        if (!_proofHistoryUpdateController.isClosed) {
          _proofHistoryUpdateController.add(
            List<Map<String, dynamic>>.from(_cachedProofHistory),
          );
        }
        return _cachedProofHistory;
      }
    } catch (e) {
      debugPrint('[SupabaseService] getProofHistoryLogs error: $e');
    }
    _cachedProofHistory = _cachedProofHistory
        .where((r) => !isProofHistoryLogDeleted(r))
        .toList();
    return _cachedProofHistory;
  }

  static Future<int> batchDeleteProofHistoryLogs(
    Iterable<Map<String, dynamic>> logs,
  ) async {
    await _ensureDeletedProofHistoryKeysLoaded();
    final List<Map<String, dynamic>> list = logs.toList();
    if (list.isEmpty) return 0;

    final Set<String> stringIds = <String>{};
    final Set<int> intIds = <int>{};
    final Set<String> createdAts = <String>{};
    final Set<String> proofUrls = <String>{};

    for (final log in list) {
      for (final k in _extractProofHistoryIdentityKeys(log)) {
        _deletedProofHistoryLogKeys.add(k);
      }
      final String rawId = (log['id'] ?? '').toString().trim();
      if (rawId.isNotEmpty && rawId.toLowerCase() != 'null') {
        stringIds.add(rawId);
        final int? parsedInt = int.tryParse(rawId);
        if (parsedInt != null) {
          intIds.add(parsedInt);
        }
      }
      final String createdAt = (log['created_at'] ?? '').toString().trim();
      if (createdAt.isNotEmpty && createdAt.toLowerCase() != 'null') {
        createdAts.add(createdAt);
      }
      for (final k in const [
        'proof_url',
        'screenshot_url',
        'image_url',
        'proof_image_url',
      ]) {
        final String url = (log[k] ?? '').toString().trim();
        if (url.isNotEmpty && url.toLowerCase() != 'null') {
          proofUrls.add(url);
        }
      }
    }

    _cachedProofHistory.removeWhere((row) => isProofHistoryLogDeleted(row));
    _markCacheFresh('proof_history');
    if (!_proofHistoryUpdateController.isClosed) {
      _proofHistoryUpdateController.add(
        List<Map<String, dynamic>>.from(_cachedProofHistory),
      );
    }
    unawaited(_persistDeletedProofHistoryKeys());

    if (proofUrls.isNotEmpty) {
      unawaited(batchDeleteProofImagesFromStorage(proofUrls));
    }

    final List<Future<void>> deleteTasks = <Future<void>>[];
    if (intIds.isNotEmpty) {
      deleteTasks.add(
        Future(() async {
          try {
            await client
                .from('proof_history')
                .delete()
                .inFilter('id', intIds.toList());
          } catch (_) {}
        }),
      );
    }
    if (stringIds.isNotEmpty) {
      deleteTasks.add(
        Future(() async {
          try {
            await client
                .from('proof_history')
                .delete()
                .inFilter('id', stringIds.toList());
          } catch (_) {
            for (final sid in stringIds) {
              try {
                await client.from('proof_history').delete().eq('id', sid);
              } catch (_) {}
            }
          }
        }),
      );
    }
    if (createdAts.isNotEmpty) {
      deleteTasks.add(
        Future(() async {
          try {
            await client
                .from('proof_history')
                .delete()
                .inFilter('created_at', createdAts.toList());
          } catch (_) {}
        }),
      );
    }
    if (deleteTasks.isNotEmpty) {
      await Future.wait(deleteTasks);
    }
    return list.length;
  }

  // IN-MEMORY CACHES WITH TTL DEDUPLICATION PREVENTING REPEATED FETCHES ON TAB SWITCH
  static const Duration _cacheTtl = Duration(seconds: 45);
  static final Map<String, DateTime> _cacheTimestamps = {};

  static bool _isCacheFresh(String key) {
    final ts = _cacheTimestamps[key];
    if (ts == null) return false;
    return DateTime.now().difference(ts) < _cacheTtl;
  }

  static void _markCacheFresh(String key) {
    _cacheTimestamps[key] = DateTime.now();
  }

  static void invalidateCache([String? key]) {
    if (key == null) {
      _cacheTimestamps.clear();
    } else {
      _cacheTimestamps.remove(key);
    }
  }

  static List<Map<String, dynamic>> _cachedUsers = [];
  static List<Map<String, dynamic>> _cachedPosts = [];
  static List<Map<String, dynamic>> _cachedReports = [];
  static List<Map<String, dynamic>> _cachedCoinTransactions = [];
  static List<Map<String, dynamic>> _cachedNotifications = [];
  static List<Map<String, dynamic>> _cachedRooms = [];
  static List<Map<String, dynamic>> _cachedActiveMatches = [];
  static List<Map<String, dynamic>> _cachedTournaments = [];
  static List<Map<String, dynamic>> _cachedProofHistory = [];
  static List<Map<String, dynamic>> _cachedRewardClaims = [];

  static List<Map<String, dynamic>> get cachedUsers => _cachedUsers;
  static List<Map<String, dynamic>> get cachedPosts => _cachedPosts;
  static List<Map<String, dynamic>> get cachedReports => _cachedReports;
  static List<Map<String, dynamic>> get cachedCoinTransactions => _cachedCoinTransactions;
  static List<Map<String, dynamic>> get cachedNotifications => _cachedNotifications;
  static List<Map<String, dynamic>> get cachedRooms => _cachedRooms;
  static List<Map<String, dynamic>> get cachedActiveMatches => _cachedActiveMatches;
  static List<Map<String, dynamic>> get cachedTournaments => _cachedTournaments;
  static set cachedTournaments(List<Map<String, dynamic>> value) {
    _cachedTournaments = value;
  }

  /// Fetches recent tournaments into [_cachedTournaments] when empty (or when [force] is true)
  /// so fail-closed tournament reward-mode and Win Proof checks have live metadata.
  static Future<List<Map<String, dynamic>>> warmTournamentsCache({
    bool force = false,
  }) async {
    if (!force && _cachedTournaments.isNotEmpty) {
      return _cachedTournaments;
    }
    try {
      final rows = await client
          .from('tournaments')
          .select()
          .order('created_at', ascending: false)
          .limit(120);
      if (rows is List) {
        _cachedTournaments =
            rows.map((e) => Map<String, dynamic>.from(e as Map)).toList();
      }
    } catch (_) {}
    return _cachedTournaments;
  }
  static List<Map<String, dynamic>> get cachedProofHistory => _cachedProofHistory;
  static List<Map<String, dynamic>> get cachedRewardClaims => _cachedRewardClaims;
  static const String _persistentTournClaimsPrefsKey = 'persistent_tourn_reward_claims_v1';
  static const String _persistentTournClaimLocksPrefsKey =
      'persistent_tournament_claim_locks_v1';
  static const String _persistentDeletedClaimsPrefsKey =
      'persistent_deleted_reward_claim_keys_v1';
  static bool _persistentTournClaimsLoaded = false;
  static final Map<String, Map<String, dynamic>> _tournamentClaimLocks =
      <String, Map<String, dynamic>>{};
  static bool? _hasTournamentClaimLocksTable;
  static final StreamController<List<Map<String, dynamic>>> _rewardClaimsUpdateController =
      StreamController<List<Map<String, dynamic>>>.broadcast();

  static Future<void> ensurePersistentClaimStateLoaded() =>
      _loadPersistentTournClaimsIfNeeded();

  /// Normalizes any tournament `week_key` (stripping `_u_<uid>`, `_u<uid>`, and `_r<retry>` suffixes)
  /// into a canonical base key `tourn_<tournamentId>`.
  static String normalizeBaseTournamentWeekKey(String rawWeekKey) {
    String wk = rawWeekKey.trim();
    if (wk.contains('_u_')) {
      wk = wk.split('_u_').first.trim();
    } else if (wk.contains('_u')) {
      wk = wk.split('_u').first.trim();
    }
    if (wk.contains('_r')) {
      wk = wk.split('_r').first.trim();
    }
    return wk;
  }

  /// Extracts the canonical `tournament_id` from a tournament ID or `week_key` (`tourn_<id>_u_...`).
  static String extractTournamentIdFromKey(String rawKeyOrId) {
    String cleaned = normalizeBaseTournamentWeekKey(rawKeyOrId);
    if (cleaned.toLowerCase().startsWith('tourn_proof_')) {
      cleaned = cleaned.substring('tourn_proof_'.length).trim();
    } else if (cleaned.toLowerCase().startsWith('tourn_')) {
      cleaned = cleaned.substring('tourn_'.length).trim();
    }
    return cleaned;
  }

  static List<String> _buildTournamentLockLookupKeys({
    required String userId,
    String? tournamentId,
    String? weekKey,
  }) {
    final String cleanUid = userId.trim().toLowerCase();
    if (cleanUid.isEmpty) return const <String>[];
    final String uuidUid = toUuid(cleanUid).toLowerCase();
    final Set<String> userKeys = <String>{cleanUid, if (uuidUid.isNotEmpty) uuidUid};

    final Set<String> tournTokens = <String>{};
    if (tournamentId != null && tournamentId.trim().isNotEmpty) {
      final String tId = extractTournamentIdFromKey(tournamentId).toLowerCase();
      if (tId.isNotEmpty) {
        tournTokens.add(tId);
        tournTokens.add('tourn_$tId');
      }
    }
    if (weekKey != null && weekKey.trim().isNotEmpty) {
      final String baseWk = normalizeBaseTournamentWeekKey(weekKey).toLowerCase();
      final String tId = extractTournamentIdFromKey(baseWk).toLowerCase();
      if (baseWk.isNotEmpty) tournTokens.add(baseWk);
      if (tId.isNotEmpty) {
        tournTokens.add(tId);
        tournTokens.add('tourn_$tId');
      }
    }

    final List<String> keys = <String>[];
    for (final tk in tournTokens) {
      for (final uk in userKeys) {
        keys.add('$tk|$uk');
      }
    }
    return keys;
  }

  static bool isWinProofRecordMap(Map<String, dynamic>? claim) {
    if (claim == null) return false;
    final String wk = (claim['week_key'] ?? '').toString().trim().toLowerCase();
    final String tId =
        (claim['tournament_id'] ?? '').toString().trim().toLowerCase();
    final String pUid =
        (claim['player_uid'] ?? '').toString().trim().toUpperCase();
    final String pIgn =
        (claim['player_ign'] ?? '').toString().trim().toLowerCase();
    final String note =
        (claim['admin_note'] ?? '').toString().trim().toUpperCase();
    final String code =
        (claim['claim_code'] ?? '').toString().trim().toUpperCase();
    return wk.startsWith('tourn_proof_') ||
        tId.startsWith('tourn_proof_') ||
        pUid == 'WIN_PROOF' ||
        pUid.startsWith('WIN_PROOF') ||
        note.startsWith('WIN_PROOF|') ||
        code.startsWith('#PRF-') ||
        pIgn.startsWith('http://') ||
        pIgn.startsWith('https://');
  }

  static bool _isValidLockedClaimRecord(Map<String, dynamic>? lock) {
    if (lock == null || isWinProofRecordMap(lock)) return false;
    final String status =
        (lock['status'] ?? '').toString().trim().toLowerCase();
    if (status == 'deleted' || status == 'rejected') {
      return true;
    }
    final String pUid =
        (lock['player_uid'] ?? '').toString().trim().toUpperCase();
    if (pUid.isEmpty ||
        pUid == 'UNCLAIMED' ||
        pUid == 'WIN_PROOF' ||
        pUid == 'N/A' ||
        pUid.startsWith('HTTP://') ||
        pUid.startsWith('HTTPS://')) {
      return false;
    }
    return true;
  }

  /// Synchronously records an append-only permanent tournament claim lock in memory
  /// and schedules local SharedPreferences persistence. Never downgrades `'delivered'` status.
  static Map<String, dynamic> recordPermanentTournamentClaimLockSync({
    required String userId,
    String? tournamentId,
    String? weekKey,
    String? gameName,
    String? claimCode,
    String? teamId,
    String? teamName,
    String? playerUid,
    String? playerIgn,
    String? rewardLabel,
    int? shareAmountPkr,
    String status = 'delivered',
    String? deliveredAt,
    bool persistToPrefs = true,
  }) {
    final String rawWkCheck = (weekKey ?? '').trim().toLowerCase();
    final String rawTournCheck = (tournamentId ?? '').trim().toLowerCase();
    final String rawPuidCheck = (playerUid ?? '').trim().toUpperCase();
    final String rawPignCheck = (playerIgn ?? '').trim().toLowerCase();
    final String rawCodeCheck = (claimCode ?? '').trim().toUpperCase();
    final String incomingStatusCheck = status.trim().toLowerCase();
    final bool isDeletedOrRejectedLock =
        incomingStatusCheck == 'deleted' ||
        incomingStatusCheck == 'rejected' ||
        rawPuidCheck == 'DELETED' ||
        rawPuidCheck == 'DELETED_BY_ADMIN';
    if (rawWkCheck.startsWith('tourn_proof_') ||
        rawTournCheck.startsWith('tourn_proof_') ||
        rawCodeCheck.startsWith('#PRF-') ||
        (!isDeletedOrRejectedLock &&
            (rawPuidCheck.isEmpty ||
                rawPuidCheck == 'UNCLAIMED' ||
                rawPuidCheck == 'WIN_PROOF' ||
                rawPuidCheck.startsWith('WIN_PROOF') ||
                rawPuidCheck == 'N/A')) ||
        rawPuidCheck.startsWith('HTTP://') ||
        rawPuidCheck.startsWith('HTTPS://') ||
        rawPignCheck.startsWith('http://') ||
        rawPignCheck.startsWith('https://')) {
      return const <String, dynamic>{};
    }

    final String cleanUid = userId.trim();
    final String effectiveBaseWk = normalizeBaseTournamentWeekKey(
      (weekKey != null && weekKey.trim().isNotEmpty)
          ? weekKey.trim()
          : ((tournamentId != null && tournamentId.trim().isNotEmpty)
              ? (tournamentId.trim().toLowerCase().startsWith('tourn_')
                  ? tournamentId.trim()
                  : 'tourn_${tournamentId.trim()}')
              : ''),
    );
    final String effectiveTournId = extractTournamentIdFromKey(
      (tournamentId != null && tournamentId.trim().isNotEmpty)
          ? tournamentId.trim()
          : effectiveBaseWk,
    );
    if (cleanUid.isEmpty || (effectiveTournId.isEmpty && effectiveBaseWk.isEmpty)) {
      return const <String, dynamic>{};
    }

    final List<String> lookupKeys = _buildTournamentLockLookupKeys(
      userId: cleanUid,
      tournamentId: effectiveTournId,
      weekKey: effectiveBaseWk,
    );
    if (lookupKeys.isEmpty) return const <String, dynamic>{};

    Map<String, dynamic>? existing;
    for (final k in lookupKeys) {
      if (_tournamentClaimLocks.containsKey(k)) {
        final candidate = _tournamentClaimLocks[k];
        if (_isValidLockedClaimRecord(candidate)) {
          existing = candidate;
          break;
        } else {
          _tournamentClaimLocks.remove(k);
        }
      }
    }

    final String incomingStatus = status.trim().toLowerCase();
    final String existingStatus =
        (existing?['status'] ?? '').toString().trim().toLowerCase();
    final bool isDelivered =
        incomingStatus == 'delivered' || existingStatus == 'delivered';
    final String resolvedStatus = isDelivered
        ? 'delivered'
        : (incomingStatus.isNotEmpty && incomingStatus != 'unclaimed'
            ? incomingStatus
            : (existingStatus.isNotEmpty ? existingStatus : 'claimed'));
    final String nowIso = DateTime.now().toUtc().toIso8601String();

    final Map<String, dynamic> lockRecord = <String, dynamic>{
      if (existing != null) ...existing,
      'tournament_id': effectiveTournId.isNotEmpty ? effectiveTournId : effectiveBaseWk,
      'user_id': cleanUid,
      'week_key': effectiveBaseWk.isNotEmpty
          ? effectiveBaseWk
          : 'tourn_$effectiveTournId',
      if (gameName != null && gameName.trim().isNotEmpty)
        'game_name': gameName.trim().toLowerCase(),
      if (claimCode != null && claimCode.trim().isNotEmpty)
        'claim_code': claimCode.trim(),
      if (teamId != null && teamId.trim().isNotEmpty) 'team_id': teamId.trim(),
      if (teamName != null && teamName.trim().isNotEmpty)
        'team_name': teamName.trim(),
      if (playerUid != null &&
          playerUid.trim().isNotEmpty &&
          playerUid.trim().toUpperCase() != 'UNCLAIMED')
        'player_uid': playerUid.trim(),
      if (playerIgn != null && playerIgn.trim().isNotEmpty)
        'player_ign': playerIgn.trim(),
      if (rewardLabel != null && rewardLabel.trim().isNotEmpty)
        'reward_label': rewardLabel.trim(),
      if (shareAmountPkr != null && shareAmountPkr > 0)
        'share_amount_pkr': shareAmountPkr,
      'status': resolvedStatus,
      'locked_at': existing?['locked_at'] ?? nowIso,
      if (isDelivered)
        'delivered_at': (deliveredAt != null && deliveredAt.trim().isNotEmpty)
            ? deliveredAt.trim()
            : (existing?['delivered_at'] ?? nowIso),
    };

    for (final k in lookupKeys) {
      _tournamentClaimLocks[k] = lockRecord;
    }

    if (persistToPrefs) {
      unawaited(_savePersistentTournClaims());
    }
    return lockRecord;
  }

  /// Records an append-only permanent tournament claim lock in memory, SharedPreferences,
  /// and Supabase `public.tournament_claim_locks` (best-effort, non-blocking on missing table).
  static Future<void> recordPermanentTournamentClaimLock({
    required String userId,
    String? tournamentId,
    String? weekKey,
    String? gameName,
    String? claimCode,
    String? teamId,
    String? teamName,
    String? playerUid,
    String? playerIgn,
    String? rewardLabel,
    int? shareAmountPkr,
    String status = 'delivered',
    String? deliveredAt,
  }) async {
    await _loadPersistentTournClaimsIfNeeded();
    final Map<String, dynamic> lockRecord = recordPermanentTournamentClaimLockSync(
      userId: userId,
      tournamentId: tournamentId,
      weekKey: weekKey,
      gameName: gameName,
      claimCode: claimCode,
      teamId: teamId,
      teamName: teamName,
      playerUid: playerUid,
      playerIgn: playerIgn,
      rewardLabel: rewardLabel,
      shareAmountPkr: shareAmountPkr,
      status: status,
      deliveredAt: deliveredAt,
      persistToPrefs: true,
    );
    if (lockRecord.isEmpty) return;

    if (_hasTournamentClaimLocksTable == false) return;
    try {
      final String tId = (lockRecord['tournament_id'] ?? '').toString().trim();
      final String uid = (lockRecord['user_id'] ?? '').toString().trim();
      if (tId.isEmpty || uid.isEmpty) return;
      await client.from('tournament_claim_locks').upsert(
        {
          'tournament_id': tId,
          'user_id': uid,
          'week_key': lockRecord['week_key'],
          'game_name': lockRecord['game_name'],
          'claim_code': lockRecord['claim_code'],
          'team_id': lockRecord['team_id'],
          'team_name': lockRecord['team_name'],
          'player_uid': lockRecord['player_uid'],
          'player_ign': lockRecord['player_ign'],
          'reward_label': lockRecord['reward_label'],
          'share_amount_pkr': lockRecord['share_amount_pkr'] ?? 375,
          'status': lockRecord['status'] ?? 'delivered',
          'locked_at': lockRecord['locked_at'],
          'delivered_at': lockRecord['delivered_at'],
        },
        onConflict: 'tournament_id,user_id',
      );
      _hasTournamentClaimLocksTable = true;
    } catch (e) {
      final String errStr = e.toString().toLowerCase();
      if (errStr.contains('42p01') ||
          errStr.contains('pgrst205') ||
          errStr.contains('does not exist') ||
          errStr.contains('relation')) {
        _hasTournamentClaimLocksTable = false;
      }
    }
  }

  /// Fetches permanent tournament claim locks for [userId] from Supabase `public.tournament_claim_locks`
  /// (if available) and merges them into the permanent local cache.
  static Future<void> fetchTournamentClaimLocks({
    String? userId,
    bool forceRefresh = false,
  }) async {
    await _loadPersistentTournClaimsIfNeeded();
    if (_hasTournamentClaimLocksTable == false) return;
    final String cleanUid = (userId ?? '').trim();
    final String cleanUuid = cleanUid.isNotEmpty ? toUuid(cleanUid) : '';
    final String cacheKey = cleanUid.isNotEmpty
        ? 'tourn_claim_locks:$cleanUid'
        : 'tourn_claim_locks:all';
    if (!forceRefresh && _isCacheFresh(cacheKey)) return;

    try {
      final dynamic res = cleanUid.isNotEmpty
          ? await client
              .from('tournament_claim_locks')
              .select()
              .or('user_id.eq.$cleanUid,user_id.eq.$cleanUuid')
              .limit(50)
              .timeout(const Duration(seconds: 6))
          : await client
              .from('tournament_claim_locks')
              .select()
              .limit(100)
              .timeout(const Duration(seconds: 6));
      _hasTournamentClaimLocksTable = true;
      if (res is List) {
        for (final raw in res) {
          if (raw is Map) {
            final map = Map<String, dynamic>.from(raw);
            if (!_isValidLockedClaimRecord(map)) {
              final String badTid = (map['tournament_id'] ?? '').toString().trim();
              final String badUid = (map['user_id'] ?? '').toString().trim();
              if (badTid.isNotEmpty && badUid.isNotEmpty) {
                unawaited(
                  client
                      .from('tournament_claim_locks')
                      .delete()
                      .eq('tournament_id', badTid)
                      .eq('user_id', badUid),
                );
              }
              continue;
            }
            recordPermanentTournamentClaimLockSync(
              userId: (map['user_id'] ?? '').toString(),
              tournamentId: (map['tournament_id'] ?? '').toString(),
              weekKey: (map['week_key'] ?? '').toString(),
              gameName: (map['game_name'] ?? '').toString(),
              claimCode: (map['claim_code'] ?? '').toString(),
              teamId: (map['team_id'] ?? '').toString(),
              teamName: (map['team_name'] ?? '').toString(),
              playerUid: (map['player_uid'] ?? '').toString(),
              playerIgn: (map['player_ign'] ?? '').toString(),
              rewardLabel: (map['reward_label'] ?? '').toString(),
              shareAmountPkr: (map['share_amount_pkr'] as num?)?.toInt(),
              status: (map['status'] ?? 'delivered').toString(),
              deliveredAt: (map['delivered_at'] ?? '').toString(),
              persistToPrefs: false,
            );
          }
        }
        unawaited(_savePersistentTournClaims());
      }
      _markCacheFresh(cacheKey);
    } catch (e) {
      final String errStr = e.toString().toLowerCase();
      if (errStr.contains('42p01') ||
          errStr.contains('pgrst205') ||
          errStr.contains('does not exist') ||
          errStr.contains('relation')) {
        _hasTournamentClaimLocksTable = false;
      }
    }
  }

  static String _normalizeCanonicalGame(String? rawGame) {
    final clean = (rawGame ?? '').trim().toLowerCase();
    if (clean.isEmpty || clean == 'null') return '';
    if (clean == 'pubg' ||
        clean == 'pubg_mobile' ||
        clean == 'pubg mobile' ||
        clean == 'bgmi' ||
        clean == 'uc' ||
        clean.contains('pubg') ||
        clean.contains('bgmi')) {
      return 'pubg';
    }
    if (clean == 'free_fire' ||
        clean == 'free fire' ||
        clean == 'freefire' ||
        clean == 'ff' ||
        clean.contains('free fire') ||
        clean.contains('free_fire') ||
        clean.contains('diamond')) {
      return 'free_fire';
    }
    return clean;
  }

  /// Returns the permanent tournament claim lock record for `(tournamentId/weekKey, userId)` if locked.
  static Map<String, dynamic>? getPermanentTournamentClaimLock({
    required String userId,
    String? tournamentId,
    String? weekKey,
    String? gameName,
  }) {
    final String cleanUid = userId.trim().toLowerCase();
    if (cleanUid.isEmpty) return null;
    final String cleanUuid = toUuid(cleanUid).toLowerCase();
    final String normGame = _normalizeCanonicalGame(gameName);

    final List<String> lookupKeys = _buildTournamentLockLookupKeys(
      userId: cleanUid,
      tournamentId: tournamentId,
      weekKey: weekKey,
    );
    final bool hasSpecificNonSyntheticTourn =
        ((tournamentId != null &&
                tournamentId.trim().isNotEmpty &&
                !tournamentId.toLowerCase().contains('_w')) ||
            (weekKey != null &&
                weekKey.trim().isNotEmpty &&
                !weekKey.toLowerCase().contains('_w')));
    for (final k in lookupKeys) {
      final lock = _tournamentClaimLocks[k];
      if (lock != null && _isValidLockedClaimRecord(lock)) {
        final String lStatus =
            (lock['status'] ?? '').toString().trim().toLowerCase();
        final String lPuid =
            (lock['player_uid'] ?? '').toString().trim().toUpperCase();
        if (lStatus == 'deleted' ||
            lPuid == 'DELETED' ||
            lPuid == 'DELETED_BY_ADMIN') {
          return Map<String, dynamic>.from(lock);
        }
        final String lGame = _normalizeCanonicalGame(
          (lock['game_name'] ?? lock['reward_label'] ?? '').toString(),
        );
        if (hasSpecificNonSyntheticTourn ||
            normGame.isEmpty ||
            lGame.isEmpty ||
            lGame == normGame) {
          return Map<String, dynamic>.from(lock);
        }
      }
    }

    // If no specific tournamentId/weekKey was passed (or if checking by game), find any non-deleted matching lock for this user & game
    if ((tournamentId == null || tournamentId.trim().isEmpty) &&
        (weekKey == null || weekKey.trim().isEmpty)) {
      for (final lock in _tournamentClaimLocks.values) {
        if (!_isValidLockedClaimRecord(lock)) continue;
        final String lStatus =
            (lock['status'] ?? '').toString().trim().toLowerCase();
        final String lPuid =
            (lock['player_uid'] ?? '').toString().trim().toUpperCase();
        if (lStatus == 'deleted' ||
            lPuid == 'DELETED' ||
            lPuid == 'DELETED_BY_ADMIN') {
          continue;
        }
        final String lUid = (lock['user_id'] ?? '').toString().trim().toLowerCase();
        final String lUuid = lUid.isNotEmpty ? toUuid(lUid).toLowerCase() : '';
        final bool sameUser =
            lUid == cleanUid || (cleanUuid.isNotEmpty && lUuid == cleanUuid);
        if (!sameUser) continue;
        final String lGame = _normalizeCanonicalGame(
          (lock['game_name'] ?? lock['reward_label'] ?? '').toString(),
        );
        if (normGame.isNotEmpty && lGame != normGame) continue;
        return Map<String, dynamic>.from(lock);
      }
    }
    return null;
  }

  /// Returns true if `(tournamentId/weekKey, userId)` has a permanent claim lock, was deleted, OR has an active/delivered claim.
  static bool isTournamentClaimLockedForUser({
    required String userId,
    String? tournamentId,
    String? weekKey,
    String? gameName,
  }) {
    final lock = getPermanentTournamentClaimLock(
      userId: userId,
      tournamentId: tournamentId,
      weekKey: weekKey,
      gameName: gameName,
    );
    if (lock != null) return true;

    final String cleanUid = userId.trim().toLowerCase();
    if (cleanUid.isEmpty) return false;
    final String cleanUuid = toUuid(cleanUid).toLowerCase();
    final String normGame = _normalizeCanonicalGame(gameName);
    final String targetBaseWk = normalizeBaseTournamentWeekKey(
      (weekKey != null && weekKey.trim().isNotEmpty)
          ? weekKey.trim()
          : ((tournamentId != null && tournamentId.trim().isNotEmpty)
              ? (tournamentId.trim().toLowerCase().startsWith('tourn_')
                  ? tournamentId.trim()
                  : 'tourn_${tournamentId.trim()}')
              : ''),
    ).toLowerCase();

    if (targetBaseWk.isNotEmpty) {
      if (_deletedRewardClaimIdentityKeys.contains('ubw:$cleanUid|$targetBaseWk') ||
          (cleanUuid.isNotEmpty &&
              _deletedRewardClaimIdentityKeys.contains('ubw:$cleanUuid|$targetBaseWk')) ||
          _deletedRewardClaimIdentityKeys.contains('bw:$targetBaseWk')) {
        return true;
      }
    }

    for (final c in _cachedRewardClaims) {
      if (isWinProofRecordMap(c)) continue;
      final String cWk = (c['week_key'] ?? '').toString().trim();
      if (!cWk.toLowerCase().startsWith('tourn_')) continue;
      final String cStatus = (c['status'] ?? '').toString().trim().toLowerCase();
      if (cStatus.isEmpty || cStatus == 'unclaimed') {
        continue;
      }
      final String cPuid = (c['player_uid'] ?? '').toString().trim().toUpperCase();
      if ((cPuid.isEmpty || cPuid == 'UNCLAIMED' || cPuid == 'WIN_PROOF') &&
          cStatus != 'rejected' &&
          cStatus != 'deleted' &&
          cPuid != 'DELETED') {
        continue;
      }
      final String cUid = (c['user_id'] ?? '').toString().trim().toLowerCase();
      if (cUid.isEmpty) continue;
      final String cUuid = toUuid(cUid).toLowerCase();
      final bool sameUser =
          cUid == cleanUid || (cleanUuid.isNotEmpty && cUuid == cleanUuid);
      if (!sameUser) continue;
      final String cGame = _normalizeCanonicalGame(
        (c['game_name'] ?? c['reward_label'] ?? '').toString(),
      );
      final String cBaseWk = normalizeBaseTournamentWeekKey(cWk).toLowerCase();
      if (targetBaseWk.isNotEmpty) {
        if (cBaseWk == targetBaseWk &&
            (!targetBaseWk.contains('_w') ||
                normGame.isEmpty ||
                cGame.isEmpty ||
                cGame == normGame)) {
          return true;
        }
      } else if (normGame.isEmpty || cGame == normGame) {
        return true;
      }
    }
    return false;
  }

  /// Returns all base tournament `week_key`s (`tourn_<tournamentId>`) permanently locked for [userId].
  static Set<String> getLockedTournamentBaseWeekKeysForUser(
    String userId, {
    String? gameName,
  }) {
    final String cleanUid = userId.trim().toLowerCase();
    if (cleanUid.isEmpty) return const <String>{};
    final String cleanUuid = toUuid(cleanUid).toLowerCase();
    final String normGame = _normalizeCanonicalGame(gameName);
    final Set<String> lockedBaseKeys = <String>{};

    for (final lock in _tournamentClaimLocks.values) {
      if (!_isValidLockedClaimRecord(lock)) continue;
      final String lUid = (lock['user_id'] ?? '').toString().trim().toLowerCase();
      final String lUuid = lUid.isNotEmpty ? toUuid(lUid).toLowerCase() : '';
      final bool sameUser =
          lUid == cleanUid || (cleanUuid.isNotEmpty && lUuid == cleanUuid);
      if (!sameUser) continue;
      final String lGame = _normalizeCanonicalGame(
        (lock['game_name'] ?? lock['reward_label'] ?? '').toString(),
      );
      if (normGame.isNotEmpty && lGame.isNotEmpty && lGame != normGame) continue;
      final String wk = (lock['week_key'] ?? '').toString().trim();
      final String tId = (lock['tournament_id'] ?? '').toString().trim();
      final String baseWk = normalizeBaseTournamentWeekKey(
        wk.isNotEmpty ? wk : (tId.isNotEmpty ? 'tourn_$tId' : ''),
      ).toLowerCase();
      if (baseWk.isNotEmpty && !baseWk.startsWith('tourn_proof_')) {
        lockedBaseKeys.add(baseWk);
      }
    }
    return lockedBaseKeys;
  }

  static Future<void> _loadPersistentTournClaimsIfNeeded() async {
    if (_persistentTournClaimsLoaded) return;
    _persistentTournClaimsLoaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final rawDeletedJson = prefs.getString(_persistentDeletedClaimsPrefsKey);
      if (rawDeletedJson != null && rawDeletedJson.trim().isNotEmpty) {
        final decodedDeleted = jsonDecode(rawDeletedJson);
        if (decodedDeleted is List) {
          for (final item in decodedDeleted) {
            final k = (item ?? '').toString().trim();
            if (k.isNotEmpty) {
              _deletedRewardClaimIdentityKeys.add(k);
            }
          }
        }
      }
      final rawLocksJson = prefs.getString(_persistentTournClaimLocksPrefsKey);
      if (rawLocksJson != null && rawLocksJson.trim().isNotEmpty) {
        final decodedLocks = jsonDecode(rawLocksJson);
        if (decodedLocks is List) {
          for (final item in decodedLocks) {
            if (item is Map) {
              final map = Map<String, dynamic>.from(item);
              if (!_isValidLockedClaimRecord(map)) continue;
              recordPermanentTournamentClaimLockSync(
                userId: (map['user_id'] ?? '').toString(),
                tournamentId: (map['tournament_id'] ?? '').toString(),
                weekKey: (map['week_key'] ?? '').toString(),
                gameName: (map['game_name'] ?? '').toString(),
                claimCode: (map['claim_code'] ?? '').toString(),
                teamId: (map['team_id'] ?? '').toString(),
                teamName: (map['team_name'] ?? '').toString(),
                playerUid: (map['player_uid'] ?? '').toString(),
                playerIgn: (map['player_ign'] ?? '').toString(),
                rewardLabel: (map['reward_label'] ?? '').toString(),
                shareAmountPkr: (map['share_amount_pkr'] as num?)?.toInt(),
                status: (map['status'] ?? 'delivered').toString(),
                deliveredAt: (map['delivered_at'] ?? '').toString(),
                persistToPrefs: false,
              );
            }
          }
        }
      }
      final rawJson = prefs.getString(_persistentTournClaimsPrefsKey);
      if (rawJson != null && rawJson.trim().isNotEmpty) {
        final decoded = jsonDecode(rawJson);
        if (decoded is List) {
          for (final item in decoded) {
            if (item is Map) {
              final mapItem = Map<String, dynamic>.from(item);
              if (isWinProofRecordMap(mapItem)) continue;
              if (isRewardClaimDeletedInSession(mapItem)) continue;
              final String wkLower =
                  (mapItem['week_key'] ?? '').toString().trim().toLowerCase();
              final String stLower =
                  (mapItem['status'] ?? '').toString().trim().toLowerCase();
              // Never reload synthetic _w unclaimed slots from prefs
              if (wkLower.contains('_w') && stLower == 'unclaimed') continue;
              upsertCachedRewardClaim(
                mapItem,
                persistToPrefs: false,
              );
            }
          }
        }
      }
    } catch (_) {}
  }

  static Future<void> _savePersistentTournClaims() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final tournClaims = _cachedRewardClaims.where((c) {
        if (isWinProofRecordMap(c)) return false;
        if (isRewardClaimDeletedInSession(c)) return false;
        final wk = (c['week_key'] ?? '').toString().trim().toLowerCase();
        final st = (c['status'] ?? '').toString().trim().toLowerCase();
        if (wk.contains('_w') && st == 'unclaimed') return false;
        return wk.startsWith('tourn_');
      }).toList();
      await prefs.setString(_persistentTournClaimsPrefsKey, jsonEncode(tournClaims));

      if (_deletedRewardClaimIdentityKeys.isNotEmpty) {
        final List<String> delList = _deletedRewardClaimIdentityKeys.toList();
        final List<String> cappedDelList = delList.length > 2000
            ? delList.sublist(delList.length - 2000)
            : delList;
        await prefs.setString(
          _persistentDeletedClaimsPrefsKey,
          jsonEncode(cappedDelList),
        );
      }

      // Also persist deduplicated permanent tournament claim locks
      final Map<String, Map<String, dynamic>> uniqueLocks =
          <String, Map<String, dynamic>>{};
      for (final lock in _tournamentClaimLocks.values) {
        if (!_isValidLockedClaimRecord(lock)) continue;
        final String tId =
            (lock['tournament_id'] ?? '').toString().trim().toLowerCase();
        final String uid =
            toUuid((lock['user_id'] ?? '').toString().trim()).toLowerCase();
        if (tId.isNotEmpty && uid.isNotEmpty) {
          uniqueLocks['$tId|$uid'] = lock;
        }
      }
      await prefs.setString(
        _persistentTournClaimLocksPrefsKey,
        jsonEncode(uniqueLocks.values.toList()),
      );
    } catch (_) {}
  }

  static final Set<String> _deletedRewardClaimIdentityKeys = <String>{};
  static final RegExp _uuidPattern = RegExp(
    r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
  );

  static List<String> _claimDeletionKeysForRow(Map<String, dynamic>? claim) {
    if (claim == null) return const <String>[];
    final List<String> keys = <String>[];
    final String id = (claim['id'] ?? '').toString().trim().toLowerCase();
    final String code =
        (claim['claim_code'] ?? '').toString().trim().toLowerCase();
    final String uid =
        (claim['user_id'] ?? '').toString().trim().toLowerCase();
    final String uidUuid = uid.isNotEmpty ? toUuid(uid).toLowerCase() : '';
    final String wk =
        (claim['week_key'] ?? '').toString().trim().toLowerCase();
    final String baseWk = wk.isNotEmpty
        ? normalizeBaseTournamentWeekKey(wk).toLowerCase()
        : '';
    if (id.isNotEmpty) keys.add('id:$id');
    if (code.isNotEmpty) keys.add('code:$code');
    if (wk.startsWith('tourn_proof_')) keys.add('proof_wk:$wk');
    if (uid.isNotEmpty && wk.isNotEmpty) {
      keys.add('uw:$uid|$wk');
      if (uidUuid.isNotEmpty) keys.add('uw:$uidUuid|$wk');
    }
    if (uid.isNotEmpty && baseWk.isNotEmpty) {
      keys.add('ubw:$uid|$baseWk');
      if (uidUuid.isNotEmpty) keys.add('ubw:$uidUuid|$baseWk');
    }
    return keys;
  }

  static bool isRewardClaimDeletedInSession(Map<String, dynamic>? claim) {
    if (claim == null) return false;
    final String status =
        (claim['status'] ?? '').toString().trim().toLowerCase();
    final String pUid =
        (claim['player_uid'] ?? '').toString().trim().toUpperCase();
    final String note =
        (claim['admin_note'] ?? '').toString().trim().toUpperCase();
    if (status == 'deleted' ||
        pUid == 'DELETED' ||
        pUid == 'DELETED_BY_ADMIN' ||
        note.contains('DELETED_BY_ADMIN')) {
      return true;
    }
    if (_deletedRewardClaimIdentityKeys.isEmpty) return false;
    for (final k in _claimDeletionKeysForRow(claim)) {
      if (_deletedRewardClaimIdentityKeys.contains(k)) return true;
    }
    return false;
  }

  static void clearDeletedRewardClaimInSession(Map<String, dynamic>? claim) {
    if (claim == null || _deletedRewardClaimIdentityKeys.isEmpty) return;
    for (final k in _claimDeletionKeysForRow(claim)) {
      _deletedRewardClaimIdentityKeys.remove(k);
    }
    unawaited(_savePersistentTournClaims());
  }

  static String _normalizeClaimGameKeyForCache(Map<String, dynamic> claim) {
    final String rawGame =
        (claim['game_name'] ?? claim['game'] ?? '').toString().trim().toLowerCase();
    if (rawGame.contains('pubg') || rawGame.contains('bgmi')) {
      return 'pubg_mobile';
    }
    if (rawGame.contains('free') || rawGame == 'ff') {
      return 'free_fire';
    }
    if (rawGame.isNotEmpty) {
      return rawGame.replaceAll(RegExp(r'\s+'), '_');
    }
    final String label =
        (claim['reward_label'] ?? claim['title'] ?? '').toString().trim().toLowerCase();
    if (RegExp(r'\buc\b').hasMatch(label) ||
        label.contains('pubg') ||
        label.contains('bgmi')) {
      return 'pubg_mobile';
    }
    if (label.contains('diamond') || label.contains('free fire')) {
      return 'free_fire';
    }
    return '';
  }

  static void upsertCachedRewardClaim(
    Map<String, dynamic> claim, {
    bool persistToPrefs = true,
    bool allowReinsertDeleted = false,
  }) {
    final String id = (claim['id'] ?? '').toString().trim();
    final String code = (claim['claim_code'] ?? '').toString().trim();
    if (id.isEmpty && code.isEmpty) return;
    if (allowReinsertDeleted) {
      clearDeletedRewardClaimInSession(claim);
    } else if (isRewardClaimDeletedInSession(claim)) {
      return;
    }

    final Map<String, dynamic> normalizedClaim = Map<String, dynamic>.from(claim);
    final String status =
        (normalizedClaim['status'] ?? '').toString().trim().toLowerCase();
    final String rawDeliveredAt =
        (normalizedClaim['delivered_at'] ?? '').toString().trim();
    final String targetUid =
        (normalizedClaim['user_id'] ?? '').toString().trim().toLowerCase();
    final String targetUidUuid =
        targetUid.isNotEmpty ? toUuid(targetUid).toLowerCase() : '';
    final String targetGame = _normalizeClaimGameKeyForCache(normalizedClaim);
    final String rawWk = (normalizedClaim['week_key'] ?? '').toString().trim();
    final bool isWinProofRecord = isWinProofRecordMap(normalizedClaim);
    if (isWinProofRecord && (status == 'delivered' || status == 'rejected')) {
      _cachedRewardClaims.removeWhere((c) {
        final String cId = (c['id'] ?? '').toString().trim();
        final String cCode = (c['claim_code'] ?? '').toString().trim();
        final String cWk = (c['week_key'] ?? '').toString().trim();
        return (id.isNotEmpty && cId == id) ||
            (code.isNotEmpty && cCode == code) ||
            (rawWk.isNotEmpty && cWk.toLowerCase() == rawWk.toLowerCase());
      });
      if (!_rewardClaimsUpdateController.isClosed) {
        _rewardClaimsUpdateController.add(_cachedRewardClaims);
      }
      return;
    }

    final String baseWk = rawWk.split('_u_').first.split('_r').first.trim();
    final bool isIncomingTourn =
        !isWinProofRecord && rawWk.toLowerCase().startsWith('tourn_');

    // Automatically record a permanent tournament claim lock ONLY when a tournament claim
    // is marked 'delivered' for (tournament_id, user_id) with a valid player Game UID.
    if (isIncomingTourn &&
        targetUid.isNotEmpty &&
        baseWk.isNotEmpty &&
        status == 'delivered') {
      recordPermanentTournamentClaimLockSync(
        userId: (normalizedClaim['user_id'] ?? '').toString().trim(),
        weekKey: baseWk,
        gameName: targetGame,
        claimCode: code,
        teamId: (normalizedClaim['team_id'] ?? '').toString().trim(),
        teamName: (normalizedClaim['team_name'] ?? '').toString().trim(),
        playerUid: (normalizedClaim['player_uid'] ?? '').toString().trim(),
        playerIgn: (normalizedClaim['player_ign'] ?? '').toString().trim(),
        rewardLabel: (normalizedClaim['reward_label'] ?? '').toString().trim(),
        shareAmountPkr: (normalizedClaim['share_amount_pkr'] as num?)?.toInt(),
        status: status,
        deliveredAt: rawDeliveredAt,
        persistToPrefs: false,
      );
    }

    final updated = List<Map<String, dynamic>>.from(_cachedRewardClaims);

    // If incoming status is 'unclaimed' (and not a win proof submission), do not overwrite or re-insert
    // if this user already has a permanent lock OR a redeemed/submitted/delivered claim for the same game + baseWk.
    if (!isWinProofRecord &&
        status == 'unclaimed' &&
        targetUid.isNotEmpty &&
        baseWk.isNotEmpty) {
      if (isIncomingTourn &&
          isTournamentClaimLockedForUser(
            userId: targetUid,
            weekKey: baseWk,
            gameName: targetGame,
          )) {
        return;
      }
      final bool hasExistingRedeemed = updated.any((c) {
        if (isWinProofRecordMap(c)) return false;
        final String cWk = (c['week_key'] ?? '').toString().trim();
        final String cStatus = (c['status'] ?? '').toString().trim().toLowerCase();
        if (cStatus.isEmpty || cStatus == 'unclaimed' || cStatus == 'rejected') {
          return false;
        }
        final String cPuid =
            (c['player_uid'] ?? '').toString().trim().toUpperCase();
        if (cPuid.isEmpty || cPuid == 'UNCLAIMED' || cPuid == 'WIN_PROOF') {
          return false;
        }
        final String cUid = (c['user_id'] ?? '').toString().trim().toLowerCase();
        if (cUid.isEmpty) return false;
        final String cUidUuid = toUuid(cUid).toLowerCase();
        final bool sameUser =
            cUid == targetUid || (targetUidUuid.isNotEmpty && cUidUuid == targetUidUuid);
        if (!sameUser) return false;
        final String cGame = _normalizeClaimGameKeyForCache(c);
        if (targetGame != cGame) {
          return false;
        }
        final String cBaseWk = cWk.split('_u_').first.split('_r').first.trim();
        if (cBaseWk.toLowerCase() == baseWk.toLowerCase()) return true;
        // Also prevent synthetic _w1 unclaimed key from re-inserting if user already redeemed a tournament win for this team/game
        if (isIncomingTourn &&
            baseWk.contains('_w') &&
            cWk.toLowerCase().startsWith('tourn_')) {
          return true;
        }
        return false;
      });
      if (hasExistingRedeemed) {
        return;
      }
    }

    final int idx = updated.indexWhere((c) {
      final cId = (c['id'] ?? '').toString().trim();
      final cCode = (c['claim_code'] ?? '').toString().trim();
      if (id.isNotEmpty && cId.isNotEmpty) return cId == id;
      if (code.isNotEmpty && cCode.isNotEmpty) return cCode == code;
      return false;
    });

    if (status == 'delivered' && rawDeliveredAt.isEmpty) {
      final String existingDeliveredAt = idx >= 0
          ? (updated[idx]['delivered_at'] ?? '').toString().trim()
          : '';
      normalizedClaim['delivered_at'] = existingDeliveredAt.isNotEmpty
          ? existingDeliveredAt
          : DateTime.now().toUtc().toIso8601String();
    } else if (status == 'pending' || status == 'unclaimed') {
      normalizedClaim['delivered_at'] = null;
      if (!isWinProofRecord) {
        final String incomingProof =
            (normalizedClaim['proof_image_url'] ?? '').toString().trim();
        if (status == 'unclaimed' || incomingProof.isEmpty) {
          normalizedClaim['proof_image_url'] = null;
          normalizedClaim['delivery_proof_url'] = null;
        }
      }
    }
    if (!isWinProofRecord &&
        normalizedClaim.containsKey('proof_image_url') &&
        (normalizedClaim['proof_image_url'] ?? '').toString().trim().isEmpty) {
      normalizedClaim['proof_image_url'] = null;
      normalizedClaim['delivery_proof_url'] = null;
    }

    if (idx >= 0) {
      updated[idx] = {...updated[idx], ...normalizedClaim};
    } else {
      updated.insert(0, normalizedClaim);
    }

    // If this claim has been submitted/redeemed/delivered by the user, purge any stale
    // 'unclaimed' placeholder rows for the SAME user + game + base week cycle (and any synthetic '_w' row).
    if (!isWinProofRecord &&
        status.isNotEmpty &&
        status != 'unclaimed' &&
        status != 'rejected') {
      if (targetUid.isNotEmpty) {
        final bool isTournClaim = rawWk.toLowerCase().startsWith('tourn_');
        updated.removeWhere((c) {
          if (isWinProofRecordMap(c)) return false;
          final String cWk = (c['week_key'] ?? '').toString().trim();
          final String cStatus =
              (c['status'] ?? '').toString().trim().toLowerCase();
          if (cStatus != 'unclaimed') return false;
          final String cUid = (c['user_id'] ?? '').toString().trim().toLowerCase();
          if (cUid.isEmpty) return false;
          final String cUidUuid = toUuid(cUid).toLowerCase();
          final bool sameUser = cUid == targetUid ||
              (targetUidUuid.isNotEmpty && cUidUuid == targetUidUuid);
          if (!sameUser) return false;

          final String cGame = _normalizeClaimGameKeyForCache(c);
          if (targetGame != cGame) {
            return false;
          }

          final String cBaseWk = cWk.split('_u_').first.split('_r').first.trim();
          if (isTournClaim && cBaseWk.contains('_w')) {
            return true;
          }
          if (baseWk.isNotEmpty &&
              cBaseWk.isNotEmpty &&
              cBaseWk.toLowerCase() != baseWk.toLowerCase()) {
            return false;
          }
          return true;
        });
      }
    }

    _cachedRewardClaims = _deduplicateRewardClaims(updated);
    _cacheTimestamps.removeWhere((k, _) => k.startsWith('reward_claims'));
    if (persistToPrefs && rawWk.toLowerCase().startsWith('tourn_')) {
      unawaited(_savePersistentTournClaims());
    }
    if (!_rewardClaimsUpdateController.isClosed) {
      _rewardClaimsUpdateController.add(_cachedRewardClaims);
    }
  }

  static List<Map<String, dynamic>> _deduplicateRewardClaims(
    List<Map<String, dynamic>> claims,
  ) {
    final List<Map<String, dynamic>> filtered = claims.where((row) {
      final wk = (row['week_key'] ?? '').toString().trim().toLowerCase();
      final note = (row['admin_note'] ?? '').toString().trim();
      final pUid = (row['player_uid'] ?? '').toString().trim().toUpperCase();
      final code = (row['claim_code'] ?? '').toString().trim().toUpperCase();
      if (wk.startsWith('entry_fee_pay_') ||
          wk == 'entry_pay_account_config_global' ||
          note.startsWith('ENTRY_FEE_PAY_V1|') ||
          note.startsWith('ENTRY_PAY_CFG_V1|') ||
          pUid == 'ENTRY_FEE_PAYMENT' ||
          pUid == 'ENTRY_PAY_CONFIG' ||
          code.startsWith('#ENT-')) {
        return false;
      }
      return true;
    }).toList();
    if (filtered.length <= 1) return filtered;
    final List<Map<String, dynamic>> sorted =
        List<Map<String, dynamic>>.from(filtered);
    sorted.sort((a, b) {
      final aStatus = (a['status'] ?? 'pending').toString().trim().toLowerCase();
      final bStatus = (b['status'] ?? 'pending').toString().trim().toLowerCase();
      int statusTier(String s) {
        if (s == 'pending' ||
            s == 'new' ||
            s == 'new_request' ||
            s == 'processing' ||
            s == 'waiting' ||
            s == 'claimed' ||
            s == 'redeemed' ||
            s == 'submitted') {
          return 3;
        }
        if (s == 'delivered' || s == 'approved' || s == 'completed' || s == 'sent') {
          return 2;
        }
        if (s == 'unclaimed') return 1;
        return 0; // rejected
      }
      final int aTier = statusTier(aStatus);
      final int bTier = statusTier(bStatus);
      if (aTier != bTier) return bTier.compareTo(aTier);
      final aTime = (a['redeemed_at'] ?? a['created_at'] ?? '').toString();
      final bTime = (b['redeemed_at'] ?? b['created_at'] ?? '').toString();
      return bTime.compareTo(aTime);
    });

    final Set<String> seenClaimIdentities = <String>{};
    final Set<String> seenUserGameWeekKeys = <String>{};
    final Set<String> seenUserTournRedeemedGames = <String>{};
    final List<Map<String, dynamic>> deduplicated = <Map<String, dynamic>>[];

    for (final item in sorted) {
      final String id = (item['id'] ?? '').toString().trim();
      final String code = (item['claim_code'] ?? '').toString().trim();
      final String identityKey = id.isNotEmpty ? 'id:$id' : (code.isNotEmpty ? 'code:$code' : '');
      if (identityKey.isNotEmpty) {
        if (seenClaimIdentities.contains(identityKey)) {
          continue;
        }
        seenClaimIdentities.add(identityKey);
      }

      final String status = (item['status'] ?? 'pending').toString().trim().toLowerCase();
      if (isWinProofRecordMap(item)) {
        if (status == 'unclaimed' || status == 'pending') {
          deduplicated.add(item);
        }
        continue;
      }

      final String uid = (item['user_id'] ?? '').toString().trim().toLowerCase();
      final String uidUuid = uid.isNotEmpty ? toUuid(uid).toLowerCase() : '';
      final String game = _normalizeClaimGameKeyForCache(item);
      final String rawWeek = (item['week_key'] ?? '').toString().trim();
      final String baseWeek = rawWeek.split('_u_').first.split('_r').first.trim();

      if (uidUuid.isNotEmpty && baseWeek.isNotEmpty) {
        final String baseCycleKey = '$uidUuid|$game|${baseWeek.toLowerCase()}';
        final String userGameTournKey = '$uidUuid|$game|tourn';
        final bool isTourn = baseWeek.toLowerCase().startsWith('tourn_');
        final bool isSyntheticWinKey = baseWeek.contains('_w');
        // Only suppress duplicate 'unclaimed' placeholder rows when a real claim or permanent lock already exists
        // for THAT specific tournament/week cycle (or for synthetic _w keys when any tournament claim exists).
        if (status == 'unclaimed') {
          if (seenUserGameWeekKeys.contains(baseCycleKey) ||
              (isTourn &&
                  ((isSyntheticWinKey &&
                          seenUserTournRedeemedGames.contains(userGameTournKey)) ||
                      isTournamentClaimLockedForUser(
                        userId: uid,
                        weekKey: baseWeek,
                        gameName: game,
                      )))) {
            continue;
          }
          seenUserGameWeekKeys.add(baseCycleKey);
        } else if (status != 'rejected') {
          seenUserGameWeekKeys.add(baseCycleKey);
          if (isTourn) {
            seenUserTournRedeemedGames.add(userGameTournKey);
          }
        }
      }
      deduplicated.add(item);
    }

    deduplicated.sort((a, b) {
      final aTime = (a['redeemed_at'] ?? a['created_at'] ?? '').toString();
      final bTime = (b['redeemed_at'] ?? b['created_at'] ?? '').toString();
      return bTime.compareTo(aTime);
    });
    return deduplicated;
  }

  static Future<List<Map<String, dynamic>>> fetchRewardClaims({
    String? userId,
    int limit = 50,
    bool forceRefresh = false,
  }) async {
    await _loadPersistentTournClaimsIfNeeded();
    final String cleanUid = (userId ?? '').trim();
    unawaited(
      fetchTournamentClaimLocks(
        userId: cleanUid.isNotEmpty ? cleanUid : null,
        forceRefresh: forceRefresh,
      ),
    );
    final String cleanUuid = cleanUid.isNotEmpty ? toUuid(cleanUid) : '';
    final String cacheKey =
        cleanUid.isNotEmpty ? 'reward_claims:$cleanUid' : 'reward_claims:all';

    bool matchesUserId(Map<String, dynamic> c) {
      if (cleanUid.isEmpty) return true;
      final String u = (c['user_id'] ?? '').toString().trim();
      if (u.isEmpty) return false;
      return u.toLowerCase() == cleanUid.toLowerCase() ||
          toUuid(u).toLowerCase() == cleanUuid.toLowerCase();
    }

    if (!forceRefresh && _isCacheFresh(cacheKey) && _cachedRewardClaims.isNotEmpty) {
      if (cleanUid.isNotEmpty) {
        final cachedForUser = _cachedRewardClaims.where(matchesUserId).toList();
        if (cachedForUser.isNotEmpty) return _deduplicateRewardClaims(cachedForUser);
      } else {
        return _deduplicateRewardClaims(_cachedRewardClaims);
      }
    }

    try {
      if (cleanUid.isNotEmpty) {
        final int effectiveLimit = limit > 50 ? 25 : limit;
        final res = await client
            .from('reward_claims')
            .select()
            .or('user_id.eq.$cleanUid,user_id.eq.$cleanUuid')
            .order('created_at', ascending: false)
            .limit(effectiveLimit)
            .timeout(const Duration(seconds: 8));
        if (res is List) {
          final rawList = res.map((e) => Map<String, dynamic>.from(e as Map)).toList();
          for (final item in rawList) {
            if (isRewardClaimDeletedInSession(item)) continue;
            final String st = (item['status'] ?? '').toString().trim().toLowerCase();
            if (isWinProofRecordMap(item) && (st == 'delivered' || st == 'rejected')) {
              final String badId = (item['id'] ?? '').toString().trim();
              if (badId.isNotEmpty) {
                unawaited(client.from('reward_claims').delete().eq('id', badId));
              }
              continue;
            }
            upsertCachedRewardClaim(item, persistToPrefs: false);
          }
          unawaited(cleanupExpiredProofImages24h(rawList));
          unawaited(_savePersistentTournClaims());
          _markCacheFresh(cacheKey);
          return _deduplicateRewardClaims(
            _cachedRewardClaims.where(matchesUserId).toList(),
          );
        }
      } else {
        final int effectiveLimit = limit > 100 ? 75 : (limit < 40 ? 50 : limit);
        final res = await client
            .from('reward_claims')
            .select()
            .order('created_at', ascending: false)
            .limit(effectiveLimit)
            .timeout(const Duration(seconds: 8));

        if (res is List) {
          final List<Map<String, dynamic>> rawList = [];
          for (final raw in res) {
            if (raw is Map) {
              final mapItem = Map<String, dynamic>.from(raw);
              if (isRewardClaimDeletedInSession(mapItem)) continue;
              final String st = (mapItem['status'] ?? '').toString().trim().toLowerCase();
              if (isWinProofRecordMap(mapItem) && (st == 'delivered' || st == 'rejected')) {
                final String badId = (mapItem['id'] ?? '').toString().trim();
                if (badId.isNotEmpty) {
                  unawaited(client.from('reward_claims').delete().eq('id', badId));
                }
                continue;
              }
              rawList.add(mapItem);
              upsertCachedRewardClaim(
                mapItem,
                persistToPrefs: false,
              );
            }
          }
          unawaited(cleanupExpiredProofImages24h(rawList));
        }

        unawaited(_savePersistentTournClaims());
        _markCacheFresh(cacheKey);
        return _cachedRewardClaims;
      }
    } catch (e) {
      debugPrint('[SupabaseService] fetchRewardClaims primary error: $e');
      try {
        final rawFallback = await query(
          'reward_claims',
          filters: cleanUid.isNotEmpty ? {'user_id': 'eq.$cleanUid'} : null,
          order: 'created_at.desc',
          limit: cleanUid.isNotEmpty ? 25 : 50,
        );
        final fallback = _deduplicateRewardClaims(rawFallback);
        if (fallback.isNotEmpty) {
          for (final item in fallback) {
            upsertCachedRewardClaim(item, persistToPrefs: false);
          }
          unawaited(_savePersistentTournClaims());
          _markCacheFresh(cacheKey);
          return cleanUid.isNotEmpty
              ? _deduplicateRewardClaims(_cachedRewardClaims.where(matchesUserId).toList())
              : _cachedRewardClaims;
        }
      } catch (_) {}
    }

    if (cleanUid.isNotEmpty) {
      return _deduplicateRewardClaims(
        _cachedRewardClaims.where(matchesUserId).toList(),
      );
    }
    return _deduplicateRewardClaims(_cachedRewardClaims);
  }

  // ============================================================
  // BULLETPROOF REALTIME STREAMS (REST-FIRST + TTL CACHE + ONCANCEL CLEANUP)
  // Cancels cleanly when the listening screen/tab is disposed.
  // ============================================================

  static Stream<List<Map<String, dynamic>>> getRealtimeUsers() {
    Stream<List<Map<String, dynamic>>> stream() async* {
      if (_cachedUsers.isNotEmpty) {
        yield _cachedUsers;
      }
      while (true) {
        try {
          if (!_isCacheFresh('users') || _cachedUsers.isEmpty) {
            final res = await client
                .from('users')
                .select()
                .order('created_at', ascending: false)
                .limit(30)
                .timeout(const Duration(seconds: 4));
            if (res is List) {
              final list = List<Map<String, dynamic>>.from(res);
              if (list.isNotEmpty || _cachedUsers.isEmpty) {
                _cachedUsers = list;
                _markCacheFresh('users');
                yield list;
              }
            }
          }
        } catch (e) {
          debugPrint('getRealtimeUsers error: $e');
          if (_cachedUsers.isNotEmpty) {
            yield _cachedUsers;
          }
        }
        await Future.delayed(const Duration(seconds: 60));
      }
    }

    return stream().asBroadcastStream(onCancel: (sub) => sub.cancel());
  }

  static Stream<List<Map<String, dynamic>>> getRealtimePosts() {
    Stream<List<Map<String, dynamic>>> stream() async* {
      if (_cachedPosts.isNotEmpty) {
        yield _cachedPosts;
      }
      while (true) {
        try {
          if (!_isCacheFresh('posts') || _cachedPosts.isEmpty) {
            final res = await client
                .from('posts')
                .select()
                .order('created_at', ascending: false)
                .limit(20)
                .timeout(const Duration(seconds: 4));
            if (res is List) {
              final list = List<Map<String, dynamic>>.from(res);
              if (list.isNotEmpty || _cachedPosts.isEmpty) {
                _cachedPosts = list;
                _markCacheFresh('posts');
                yield list;
              }
            }
          }
        } catch (e) {
          debugPrint('getRealtimePosts error: $e');
          if (_cachedPosts.isNotEmpty) {
            yield _cachedPosts;
          }
        }
        await Future.delayed(const Duration(seconds: 60));
      }
    }

    return stream().asBroadcastStream(onCancel: (sub) => sub.cancel());
  }

  static Stream<List<Map<String, dynamic>>> getRealtimeReports() {
    Stream<List<Map<String, dynamic>>> stream() async* {
      _cleanupStaleRedeemRequestReports();
      if (_cachedReports.isNotEmpty) {
        yield _cachedReports.where(isRealModerationReport).toList();
      }
      while (true) {
        try {
          if (!_isCacheFresh('reports') || _cachedReports.isEmpty) {
            final res = await client
                .from('reports')
                .select()
                .order('created_at', ascending: false)
                .limit(30)
                .timeout(const Duration(seconds: 4));
            if (res is List) {
              final list = List<Map<String, dynamic>>.from(res)
                  .where(isRealModerationReport)
                  .toList();
              _cachedReports = list;
              _markCacheFresh('reports');
              yield list;
            }
          }
        } catch (e) {
          debugPrint('getRealtimeReports error: $e');
          if (_cachedReports.isNotEmpty) {
            yield _cachedReports.where(isRealModerationReport).toList();
          }
        }
        await Future.delayed(const Duration(seconds: 60));
      }
    }

    return stream().asBroadcastStream(onCancel: (sub) => sub.cancel());
  }

  static Stream<List<Map<String, dynamic>>> getRealtimeCoinTransactions() {
    Stream<List<Map<String, dynamic>>> stream() async* {
      if (_cachedCoinTransactions.isNotEmpty) {
        yield _cachedCoinTransactions;
      }
      while (true) {
        try {
          if (!_isCacheFresh('coin_transactions') || _cachedCoinTransactions.isEmpty) {
            final res = await client
                .from('coin_transactions')
                .select()
                .order('created_at', ascending: false)
                .limit(30)
                .timeout(const Duration(seconds: 4));
            if (res is List) {
              final list = List<Map<String, dynamic>>.from(res);
              if (list.isNotEmpty || _cachedCoinTransactions.isEmpty) {
                _cachedCoinTransactions = list;
                _markCacheFresh('coin_transactions');
                yield list;
              }
            }
          }
        } catch (e) {
          debugPrint('getRealtimeCoinTransactions error: $e');
          if (_cachedCoinTransactions.isNotEmpty) {
            yield _cachedCoinTransactions;
          }
        }
        await Future.delayed(const Duration(seconds: 60));
      }
    }

    return stream().asBroadcastStream(onCancel: (sub) => sub.cancel());
  }

  static Stream<List<Map<String, dynamic>>> getRealtimeNotifications() {
    Stream<List<Map<String, dynamic>>> stream() async* {
      if (_cachedNotifications.isNotEmpty) {
        yield _cachedNotifications;
      }
      while (true) {
        try {
          if (!_isCacheFresh('notifications') || _cachedNotifications.isEmpty) {
            final res = await client
                .from('notifications')
                .select()
                .order('created_at', ascending: false)
                .limit(25)
                .timeout(const Duration(seconds: 4));
            if (res is List) {
              final list = List<Map<String, dynamic>>.from(res);
              if (list.isNotEmpty || _cachedNotifications.isEmpty) {
                _cachedNotifications = list;
                _markCacheFresh('notifications');
                yield list;
              }
            }
          }
        } catch (e) {
          debugPrint('getRealtimeNotifications error: $e');
          if (_cachedNotifications.isNotEmpty) {
            yield _cachedNotifications;
          }
        }
        await Future.delayed(const Duration(seconds: 60));
      }
    }

    return stream().asBroadcastStream(onCancel: (sub) => sub.cancel());
  }

  static Stream<List<Map<String, dynamic>>> getRealtimeRooms() {
    Stream<List<Map<String, dynamic>>> stream() async* {
      if (_cachedRooms.isNotEmpty) {
        yield _cachedRooms;
      }
      while (true) {
        try {
          if (!_isCacheFresh('rooms') || _cachedRooms.isEmpty) {
            final res = await client
                .from('rooms')
                .select()
                .order('created_at', ascending: false)
                .limit(25)
                .timeout(const Duration(seconds: 4));
            if (res is List) {
              final list = List<Map<String, dynamic>>.from(res);
              if (list.isNotEmpty || _cachedRooms.isEmpty) {
                _cachedRooms = list;
                _markCacheFresh('rooms');
                yield list;
              }
            }
          }
        } catch (e) {
          debugPrint('getRealtimeRooms error: $e');
          if (_cachedRooms.isNotEmpty) {
            yield _cachedRooms;
          }
        }
        await Future.delayed(const Duration(seconds: 45));
      }
    }

    return stream().asBroadcastStream(onCancel: (sub) => sub.cancel());
  }

  static Stream<List<Map<String, dynamic>>> getRealtimeActiveMatches() {
    Stream<List<Map<String, dynamic>>> stream() async* {
      if (_cachedActiveMatches.isNotEmpty) {
        yield _cachedActiveMatches;
      }
      while (true) {
        try {
          if (!_isCacheFresh('active_matches') || _cachedActiveMatches.isEmpty) {
            final res = await client
                .from('active_matches')
                .select()
                .order('created_at', ascending: false)
                .limit(20)
                .timeout(const Duration(seconds: 4));
            if (res is List) {
              final list = List<Map<String, dynamic>>.from(res);
              if (list.isNotEmpty || _cachedActiveMatches.isEmpty) {
                _cachedActiveMatches = list;
                _markCacheFresh('active_matches');
                yield list;
              }
            }
          }
        } catch (e) {
          debugPrint('getRealtimeActiveMatches error: $e');
          if (_cachedActiveMatches.isNotEmpty) {
            yield _cachedActiveMatches;
          }
        }
        await Future.delayed(const Duration(seconds: 45));
      }
    }

    return stream().asBroadcastStream(onCancel: (sub) => sub.cancel());
  }

  static Stream<List<Map<String, dynamic>>> getRealtimeTournaments() {
    Stream<List<Map<String, dynamic>>> stream() async* {
      if (_cachedTournaments.isNotEmpty) {
        yield _cachedTournaments;
      }
      while (true) {
        try {
          if (!_isCacheFresh('tournaments') || _cachedTournaments.isEmpty) {
            final res = await client
                .from('tournaments')
                .select()
                .order('created_at', ascending: false)
                .limit(20)
                .timeout(const Duration(seconds: 4));
            if (res is List) {
              final list = List<Map<String, dynamic>>.from(res);
              if (list.isNotEmpty || _cachedTournaments.isEmpty) {
                _cachedTournaments = list;
                _markCacheFresh('tournaments');
                yield list;
              }
            }
          }
        } catch (e) {
          debugPrint('getRealtimeTournaments error: $e');
          if (_cachedTournaments.isNotEmpty) {
            yield _cachedTournaments;
          }
        }
        await Future.delayed(const Duration(seconds: 45));
      }
    }

    return stream().asBroadcastStream(onCancel: (sub) => sub.cancel());
  }

  static Stream<List<Map<String, dynamic>>> getRealtimeProofHistory() {
    late StreamController<List<Map<String, dynamic>>> controller;
    StreamSubscription<List<Map<String, dynamic>>>? updateSub;
    Timer? pollTimer;

    Future<void> poll({bool force = false}) async {
      await _ensureDeletedProofHistoryKeysLoaded();
      try {
        if (force || !_isCacheFresh('proof_history')) {
          final res = await client
              .from('proof_history')
              .select()
              .order('created_at', ascending: false)
              .limit(30)
              .timeout(const Duration(seconds: 4));
          if (res is List) {
            final list = res
                .map((r) => Map<String, dynamic>.from(r))
                .where((r) => !isProofHistoryLogDeleted(r))
                .toList();
            _cachedProofHistory = list;
            _markCacheFresh('proof_history');
            if (!controller.isClosed) {
              controller.add(List<Map<String, dynamic>>.from(list));
            }
          }
        }
      } catch (e) {
        debugPrint('getRealtimeProofHistory error: $e');
        if (!controller.isClosed) {
          controller.add(
            _cachedProofHistory
                .where((r) => !isProofHistoryLogDeleted(r))
                .toList(),
          );
        }
      }
    }

    controller = StreamController<List<Map<String, dynamic>>>.broadcast(
      onListen: () async {
        await _ensureDeletedProofHistoryKeysLoaded();
        _cachedProofHistory = _cachedProofHistory
            .where((r) => !isProofHistoryLogDeleted(r))
            .toList();
        if (!controller.isClosed) {
          controller.add(
            List<Map<String, dynamic>>.from(_cachedProofHistory),
          );
        }
        updateSub = _proofHistoryUpdateController.stream.listen((rows) {
          if (!controller.isClosed) {
            controller.add(
              rows.where((r) => !isProofHistoryLogDeleted(r)).toList(),
            );
          }
        });
        await poll();
        pollTimer = Timer.periodic(
          const Duration(seconds: 60),
          (_) => poll(),
        );
      },
      onCancel: () {
        updateSub?.cancel();
        pollTimer?.cancel();
      },
    );

    return controller.stream;
  }

  static Stream<List<Map<String, dynamic>>> getRealtimeSingleRoom(String roomId) {
    final cleanId = roomId.trim();
    if (cleanId.isEmpty) {
      return Stream.value(const <Map<String, dynamic>>[]);
    }
    Stream<List<Map<String, dynamic>>> stream() async* {
      while (true) {
        try {
          final res = await client
              .from('rooms')
              .select()
              .eq('id', cleanId)
              .limit(1)
              .timeout(const Duration(seconds: 4));
          if (res is List && res.isNotEmpty) {
            yield List<Map<String, dynamic>>.from(res);
          }
        } catch (e) {
          debugPrint('getRealtimeSingleRoom error: $e');
        }
        await Future.delayed(const Duration(seconds: 30));
      }
    }

    return stream().asBroadcastStream(onCancel: (sub) => sub.cancel());
  }

  static Stream<List<Map<String, dynamic>>> getRealtimeRoomMessages(String roomId) {
    final cleanId = roomId.trim();
    if (cleanId.isEmpty) {
      return Stream.value(const <Map<String, dynamic>>[]);
    }
    Stream<List<Map<String, dynamic>>> stream() async* {
      while (true) {
        try {
          final res = await client
              .from('messages')
              .select()
              .eq('room_id', cleanId)
              .order('created_at', ascending: true)
              .limit(50)
              .timeout(const Duration(seconds: 4));
          if (res is List) {
            yield List<Map<String, dynamic>>.from(res);
          }
        } catch (e) {
          debugPrint('getRealtimeRoomMessages error: $e');
          final errStr = e.toString().toLowerCase();
          if (errStr.contains('42p01') ||
              errStr.contains('does not exist') ||
              errStr.contains('pgrst205')) {
            yield const <Map<String, dynamic>>[];
            return;
          }
        }
        await Future.delayed(const Duration(seconds: 30));
      }
    }

    return stream().asBroadcastStream(onCancel: (sub) => sub.cancel());
  }

  static Stream<List<Map<String, dynamic>>> getRealtimeRewardClaims({String? userId}) {
    final String cleanUid = (userId ?? '').trim();
    final String cleanUuid = cleanUid.isNotEmpty ? toUuid(cleanUid) : '';

    List<Map<String, dynamic>> filterForUser(List<Map<String, dynamic>> source) {
      if (cleanUid.isEmpty) return source;
      return source.where((c) {
        final u = (c['user_id'] ?? '').toString().trim();
        if (u.isEmpty) return false;
        return u.toLowerCase() == cleanUid.toLowerCase() ||
            toUuid(u).toLowerCase() == cleanUuid.toLowerCase();
      }).toList();
    }

    final controller = StreamController<List<Map<String, dynamic>>>.broadcast();
    StreamSubscription<List<Map<String, dynamic>>>? updateSub;
    Timer? pollTimer;

    controller.onListen = () async {
      await _loadPersistentTournClaimsIfNeeded();
      if (_cachedRewardClaims.isNotEmpty && !controller.isClosed) {
        final filtered = filterForUser(_cachedRewardClaims);
        if (cleanUid.isEmpty || filtered.isNotEmpty) {
          controller.add(filtered);
        }
      }

      updateSub = _rewardClaimsUpdateController.stream.listen((latest) {
        if (!controller.isClosed) {
          controller.add(filterForUser(latest));
        }
      });

      Future<void> poll() async {
        final list = await fetchRewardClaims(
          userId: cleanUid.isEmpty ? null : cleanUid,
          limit: cleanUid.isEmpty ? 50 : 25,
        );
        if (!controller.isClosed) {
          controller.add(list);
        }
      }

      unawaited(poll());
      pollTimer = Timer.periodic(const Duration(seconds: 90), (_) {
        unawaited(poll());
      });
    };

    controller.onCancel = () {
      updateSub?.cancel();
      pollTimer?.cancel();
    };

    return controller.stream;
  }

  // ============================================================
  // PROOF IMAGE RESOLUTION, STORAGE CLEANUP & 24-HOUR EXPIRATION
  // ============================================================

  static final Set<String> _cleanedExpiredProofKeys = <String>{};

  static String resolveProofImagePublicUrl(dynamic rawValue) {
    final String raw = (rawValue ?? '').toString().trim();
    if (raw.isEmpty || raw.toLowerCase() == 'null') return '';
    if (raw.startsWith('http://') || raw.startsWith('https://')) {
      return raw;
    }
    String cleanPath = raw;
    while (cleanPath.startsWith('/')) {
      cleanPath = cleanPath.substring(1);
    }
    if (cleanPath.startsWith('reward-proofs/')) {
      return client.storage
          .from('reward-proofs')
          .getPublicUrl(cleanPath.substring('reward-proofs/'.length));
    }
    if (cleanPath.startsWith('screenshots/')) {
      return client.storage
          .from(bucketMatchProofs)
          .getPublicUrl(cleanPath.substring('screenshots/'.length));
    }
    if (cleanPath.startsWith('posts/')) {
      return client.storage
          .from(bucketPosts)
          .getPublicUrl(cleanPath.substring('posts/'.length));
    }
    if (cleanPath.startsWith('win_proofs/') ||
        cleanPath.startsWith('delivery_proofs/') ||
        cleanPath.startsWith('claim_')) {
      return client.storage.from('reward-proofs').getPublicUrl(cleanPath);
    }
    return client.storage.from('reward-proofs').getPublicUrl(cleanPath);
  }

  static String extractProofImageUrlFromRow(Map<String, dynamic>? row) {
    if (row == null) return '';
    for (final key in const [
      'proof_image_url',
      'delivery_proof_url',
      'proof_url',
      'win_proof_url',
      'image_url',
      'screenshot_url',
    ]) {
      final resolved = resolveProofImagePublicUrl(row[key]);
      if (resolved.isNotEmpty) return resolved;
    }
    final String note = (row['admin_note'] ?? '').toString().trim();
    if (note.contains('http://') || note.contains('https://')) {
      final match = RegExp(r'https?://[^\s\)\]]+').firstMatch(note);
      if (match != null) {
        final candidate = (match.group(0) ?? '').trim();
        if (candidate.contains('/storage/v1/object/') ||
            candidate.toLowerCase().endsWith('.jpg') ||
            candidate.toLowerCase().endsWith('.jpeg') ||
            candidate.toLowerCase().endsWith('.png') ||
            candidate.toLowerCase().endsWith('.webp')) {
          return candidate;
        }
      }
    }
    return '';
  }

  /// Checks whether a proof image on a reward claim or history item is older than 24 hours (1 day).
  static bool isProofImageExpired24h(
    Map<String, dynamic>? row, {
    DateTime? fallbackTimestamp,
  }) {
    if (row == null && fallbackTimestamp == null) return false;
    DateTime? refTime;
    if (row != null) {
      for (final key in const [
        'delivered_at',
        'approved_at',
        'updated_at',
        'redeemed_at',
        'submitted_at',
        'created_at',
      ]) {
        final raw = (row[key] ?? '').toString().trim();
        if (raw.isNotEmpty && raw.toLowerCase() != 'null') {
          final parsed = DateTime.tryParse(raw)?.toUtc();
          if (parsed != null) {
            refTime = parsed;
            break;
          }
        }
      }
    }
    refTime ??= fallbackTimestamp?.toUtc();
    if (refTime == null) return false;
    return DateTime.now().toUtc().difference(refTime).inHours >= 24;
  }

  static List<MapEntry<String, String>> resolveStorageTargetsForUrl(
    String rawUrl,
  ) {
    final clean = rawUrl.trim();
    if (clean.isEmpty || clean.toLowerCase() == 'null') return const [];

    final List<MapEntry<String, String>> targets = [];
    void addTarget(String bucket, String path) {
      final b = bucket.trim();
      String p = path.trim();
      while (p.startsWith('/')) {
        p = p.substring(1);
      }
      if (b.isEmpty || p.isEmpty) return;
      if (!targets.any((e) => e.key == b && e.value == p)) {
        targets.add(MapEntry(b, p));
      }
    }

    final uri = Uri.tryParse(clean);
    if (uri != null &&
        (clean.startsWith('http://') || clean.startsWith('https://'))) {
      final segments = uri.pathSegments;
      final objIdx = segments.indexOf('object');
      if (objIdx != -1) {
        int bucketIdx = objIdx + 1;
        if (bucketIdx < segments.length &&
            (segments[bucketIdx] == 'public' ||
                segments[bucketIdx] == 'authenticated' ||
                segments[bucketIdx] == 'sign')) {
          bucketIdx++;
        }
        if (bucketIdx < segments.length && bucketIdx + 1 <= segments.length) {
          final bucket = segments[bucketIdx];
          final objectPath = Uri.decodeComponent(
            segments.sublist(bucketIdx + 1).join('/'),
          );
          addTarget(bucket, objectPath);
        }
      }
      if (segments.isNotEmpty) {
        final fileName = Uri.decodeComponent(segments.last);
        if (fileName.isNotEmpty && fileName.contains('.')) {
          addTarget('reward-proofs', 'delivery_proofs/$fileName');
          addTarget('reward-proofs', 'win_proofs/$fileName');
          addTarget('reward-proofs', fileName);
          addTarget(bucketMatchProofs, fileName);
          addTarget(bucketPosts, fileName);
        }
      }
    } else {
      addTarget('reward-proofs', clean);
      if (!clean.contains('/')) {
        addTarget('reward-proofs', 'delivery_proofs/$clean');
        addTarget('reward-proofs', 'win_proofs/$clean');
      }
      addTarget(bucketMatchProofs, clean);
      addTarget(bucketPosts, clean);
    }

    return targets;
  }

  /// Removes a proof image file from Supabase Storage gracefully.
  static Future<void> deleteProofImageFromStorage(String rawUrl) async {
    await batchDeleteProofImagesFromStorage([rawUrl]);
  }

  /// Removes multiple proof image files from Supabase Storage in grouped bucket batches.
  static Future<void> batchDeleteProofImagesFromStorage(
    Iterable<String> rawUrls,
  ) async {
    final Map<String, Set<String>> pathsByBucket = <String, Set<String>>{};
    for (final rawUrl in rawUrls) {
      final targets = resolveStorageTargetsForUrl(rawUrl);
      for (final target in targets) {
        pathsByBucket.putIfAbsent(target.key, () => <String>{}).add(
              target.value,
            );
      }
    }

    for (final entry in pathsByBucket.entries) {
      final List<String> allPaths = entry.value.toList();
      const int chunkSize = 50;
      for (int i = 0; i < allPaths.length; i += chunkSize) {
        final int end =
            (i + chunkSize < allPaths.length) ? i + chunkSize : allPaths.length;
        final List<String> chunk = allPaths.sublist(i, end);
        try {
          await client.storage.from(entry.key).remove(chunk);
        } catch (_) {}
      }
    }
  }

  /// Batch removes proof images from Supabase Storage and clears the image fields on multiple reward claims
  /// without deleting the claim records themselves.
  static Future<int> batchDeleteClaimProofImagesOnly(
    List<Map<String, dynamic>> claims,
  ) async {
    if (claims.isEmpty) return 0;

    final Set<String> candidateUrls = <String>{};
    final Set<String> claimIds = <String>{};
    final Set<String> claimCodes = <String>{};
    final Set<String> tournProofWeekKeys = <String>{};
    final Set<String> tournIds = <String>{};

    for (final claim in claims) {
      for (final k in const [
        'proof_image_url',
        'delivery_proof_url',
        'proof_url',
        'win_proof_url',
        'image_url',
        'screenshot_url',
      ]) {
        final v = (claim[k] ?? '').toString().trim();
        if (v.isNotEmpty && v.toLowerCase() != 'null') {
          candidateUrls.add(v);
        }
      }
      final extracted = extractProofImageUrlFromRow(claim);
      if (extracted.isNotEmpty) {
        candidateUrls.add(extracted);
      }

      final String claimId = (claim['id'] ?? '').toString().trim();
      final String claimCode = (claim['claim_code'] ?? '').toString().trim();
      final String weekKey = (claim['week_key'] ?? '').toString().trim();

      if (claimId.isNotEmpty) claimIds.add(claimId);
      if (claimCode.isNotEmpty) claimCodes.add(claimCode);
      if (weekKey.toLowerCase().startsWith('tourn_proof_')) {
        tournProofWeekKeys.add(weekKey);
        final String tid = weekKey.substring('tourn_proof_'.length).trim();
        if (tid.isNotEmpty) tournIds.add(tid);
      }
    }

    if (candidateUrls.isNotEmpty) {
      await batchDeleteProofImagesFromStorage(candidateUrls);
    }

    if (claimIds.isNotEmpty) {
      try {
        await client
            .from('reward_claims')
            .update({'proof_image_url': null})
            .inFilter('id', claimIds.toList());
      } catch (_) {
        for (final id in claimIds) {
          try {
            await client
                .from('reward_claims')
                .update({'proof_image_url': null})
                .eq('id', id);
          } catch (_) {}
        }
      }
    }

    if (claimCodes.isNotEmpty) {
      try {
        await client
            .from('reward_claims')
            .update({'proof_image_url': null})
            .inFilter('claim_code', claimCodes.toList());
      } catch (_) {
        for (final code in claimCodes) {
          try {
            await client
                .from('reward_claims')
                .update({'proof_image_url': null})
                .eq('claim_code', code);
          } catch (_) {}
        }
      }
    }

    if (tournProofWeekKeys.isNotEmpty) {
      try {
        await client
            .from('reward_claims')
            .update({'proof_image_url': null})
            .inFilter('week_key', tournProofWeekKeys.toList());
      } catch (_) {}
    }

    if (tournIds.isNotEmpty) {
      try {
        await client
            .from('tournaments')
            .update({'proof_url': null})
            .inFilter('id', tournIds.toList());
      } catch (_) {}
    }

    for (final claim in claims) {
      final String cWk = (claim['week_key'] ?? '').toString().trim();
      final String cUid = (claim['user_id'] ?? '').toString().trim();
      final String cStatus = (claim['status'] ?? 'delivered').toString().trim().toLowerCase();
      if (cUid.isNotEmpty &&
          cWk.toLowerCase().startsWith('tourn_') &&
          !cWk.toLowerCase().startsWith('tourn_proof_') &&
          cStatus != 'unclaimed' &&
          cStatus != 'rejected') {
        unawaited(
          recordPermanentTournamentClaimLock(
            userId: cUid,
            weekKey: cWk,
            gameName: (claim['game_name'] ?? '').toString().trim(),
            claimCode: (claim['claim_code'] ?? '').toString().trim(),
            teamId: (claim['team_id'] ?? '').toString().trim(),
            teamName: (claim['team_name'] ?? '').toString().trim(),
            playerUid: (claim['player_uid'] ?? '').toString().trim(),
            playerIgn: (claim['player_ign'] ?? '').toString().trim(),
            rewardLabel: (claim['reward_label'] ?? '').toString().trim(),
            shareAmountPkr: (claim['share_amount_pkr'] as num?)?.toInt(),
            status: cStatus.isEmpty ? 'delivered' : cStatus,
            deliveredAt: (claim['delivered_at'] ?? '').toString().trim(),
          ),
        );
      }
      final updatedClaim = Map<String, dynamic>.from(claim);
      updatedClaim['proof_image_url'] = null;
      updatedClaim['delivery_proof_url'] = null;
      updatedClaim['proof_url'] = null;
      upsertCachedRewardClaim(updatedClaim);
    }

    return claims.length;
  }

  /// Batch removes user tournament win proof images from Supabase Storage and clears `proof_url`
  /// on `tournaments`, `tournament_registrations`, and `reward_claims` ('tourn_proof_<tid>').
  static Future<int> batchDeleteTournamentWinProofImagesOnly(
    List<Map<String, dynamic>> tournaments,
  ) async {
    if (tournaments.isEmpty) return 0;

    final Set<String> candidateUrls = <String>{};
    final Set<String> tournamentIds = <String>{};
    final Set<String> proofWeekKeys = <String>{};

    for (final tournament in tournaments) {
      final String tournamentId = (tournament['id'] ?? '').toString().trim();
      final directUrl = extractProofImageUrlFromRow(tournament);
      if (directUrl.isNotEmpty) {
        candidateUrls.add(directUrl);
      }
      if (tournamentId.isNotEmpty) {
        tournamentIds.add(tournamentId);
        final String wk = 'tourn_proof_$tournamentId';
        proofWeekKeys.add(wk);
        final String proofWkLower = wk.toLowerCase();
        for (final c in _cachedRewardClaims) {
          if ((c['week_key'] ?? '').toString().trim().toLowerCase() ==
              proofWkLower) {
            final cUrl = extractProofImageUrlFromRow(c);
            if (cUrl.isNotEmpty) candidateUrls.add(cUrl);
          }
        }
      }
    }

    if (candidateUrls.isNotEmpty) {
      await batchDeleteProofImagesFromStorage(candidateUrls);
    }

    if (tournamentIds.isNotEmpty) {
      try {
        await client
            .from('tournaments')
            .update({'proof_url': null})
            .inFilter('id', tournamentIds.toList());
      } catch (_) {
        for (final tid in tournamentIds) {
          try {
            await client
                .from('tournaments')
                .update({'proof_url': null})
                .eq('id', tid);
          } catch (_) {}
        }
      }

      try {
        await client
            .from('tournament_registrations')
            .update({'proof_url': null})
            .inFilter('tournament_id', tournamentIds.toList());
      } catch (_) {
        for (final tid in tournamentIds) {
          try {
            await client
                .from('tournament_registrations')
                .update({'proof_url': null})
                .eq('tournament_id', tid);
          } catch (_) {}
        }
      }

      try {
        await client
            .from('reward_claims')
            .update({'proof_image_url': null})
            .inFilter('week_key', proofWeekKeys.toList());
      } catch (_) {}
    }

    for (int i = 0; i < _cachedTournaments.length; i++) {
      final String tid = (_cachedTournaments[i]['id'] ?? '').toString().trim();
      if (tournamentIds.contains(tid)) {
        _cachedTournaments[i] = {
          ..._cachedTournaments[i],
          'proof_url': null,
          'win_proof_url': null,
          'proof_image_url': null,
        };
      }
    }

    final Set<String> lowerProofKeys =
        proofWeekKeys.map((e) => e.toLowerCase()).toSet();
    for (int i = 0; i < _cachedRewardClaims.length; i++) {
      final String wk = (_cachedRewardClaims[i]['week_key'] ?? '')
          .toString()
          .trim()
          .toLowerCase();
      if (lowerProofKeys.contains(wk)) {
        _cachedRewardClaims[i] = {
          ..._cachedRewardClaims[i],
          'proof_image_url': null,
          'proof_url': null,
        };
      }
    }
    unawaited(_savePersistentTournClaims());
    if (!_rewardClaimsUpdateController.isClosed) {
      _rewardClaimsUpdateController.add(_cachedRewardClaims);
    }

    return tournaments.length;
  }

  /// Removes only the proof image from Supabase Storage and clears the image fields on a reward claim
  /// without deleting the claim record itself.
  static Future<void> deleteClaimProofImageOnly(
    Map<String, dynamic> claim,
  ) async {
    final String claimUid = (claim['user_id'] ?? '').toString().trim();
    final String claimWk = (claim['week_key'] ?? '').toString().trim();
    final String claimStatus =
        (claim['status'] ?? 'delivered').toString().trim().toLowerCase();
    if (claimUid.isNotEmpty &&
        claimWk.toLowerCase().startsWith('tourn_') &&
        !claimWk.toLowerCase().startsWith('tourn_proof_') &&
        claimStatus != 'unclaimed' &&
        claimStatus != 'rejected') {
      unawaited(
        recordPermanentTournamentClaimLock(
          userId: claimUid,
          weekKey: claimWk,
          gameName: (claim['game_name'] ?? '').toString().trim(),
          claimCode: (claim['claim_code'] ?? '').toString().trim(),
          teamId: (claim['team_id'] ?? '').toString().trim(),
          teamName: (claim['team_name'] ?? '').toString().trim(),
          playerUid: (claim['player_uid'] ?? '').toString().trim(),
          playerIgn: (claim['player_ign'] ?? '').toString().trim(),
          rewardLabel: (claim['reward_label'] ?? '').toString().trim(),
          shareAmountPkr: (claim['share_amount_pkr'] as num?)?.toInt(),
          status: claimStatus.isEmpty ? 'delivered' : claimStatus,
          deliveredAt: (claim['delivered_at'] ?? '').toString().trim(),
        ),
      );
    }

    final Set<String> candidateUrls = <String>{};
    for (final k in const [
      'proof_image_url',
      'delivery_proof_url',
      'proof_url',
      'win_proof_url',
      'image_url',
      'screenshot_url',
    ]) {
      final v = (claim[k] ?? '').toString().trim();
      if (v.isNotEmpty && v.toLowerCase() != 'null') {
        candidateUrls.add(v);
      }
    }
    final extracted = extractProofImageUrlFromRow(claim);
    if (extracted.isNotEmpty) {
      candidateUrls.add(extracted);
    }

    for (final url in candidateUrls) {
      await deleteProofImageFromStorage(url);
    }

    final String claimId = (claim['id'] ?? '').toString().trim();
    final String claimCode = (claim['claim_code'] ?? '').toString().trim();
    final String weekKey = (claim['week_key'] ?? '').toString().trim();

    if (claimId.isNotEmpty) {
      try {
        await client
            .from('reward_claims')
            .update({'proof_image_url': null})
            .eq('id', claimId);
      } catch (_) {}
    }
    if (claimCode.isNotEmpty) {
      try {
        await client
            .from('reward_claims')
            .update({'proof_image_url': null})
            .eq('claim_code', claimCode);
      } catch (_) {}
    }
    if (weekKey.toLowerCase().startsWith('tourn_proof_')) {
      try {
        await client
            .from('reward_claims')
            .update({'proof_image_url': null})
            .eq('week_key', weekKey);
      } catch (_) {}
      final String tid = weekKey.substring('tourn_proof_'.length).trim();
      if (tid.isNotEmpty) {
        try {
          await client
              .from('tournaments')
              .update({'proof_url': null})
              .eq('id', tid);
        } catch (_) {}
      }
    }

    // Update local cache
    final updatedClaim = Map<String, dynamic>.from(claim);
    updatedClaim['proof_image_url'] = null;
    updatedClaim['delivery_proof_url'] = null;
    updatedClaim['proof_url'] = null;
    upsertCachedRewardClaim(updatedClaim);
  }

  /// Removes only the user's tournament win proof image from Supabase Storage and clears `proof_url`
  /// on `tournaments`, `tournament_registrations`, and `reward_claims` ('tourn_proof_<tid>').
  static Future<void> deleteTournamentWinProofImageOnly(
    Map<String, dynamic> tournament,
  ) async {
    final String tournamentId = (tournament['id'] ?? '').toString().trim();
    final String teamId =
        (tournament['proof_team_id'] ?? tournament['winner_team_id'] ?? '')
            .toString()
            .trim();
    final Set<String> candidateUrls = <String>{};
    final directUrl = extractProofImageUrlFromRow(tournament);
    if (directUrl.isNotEmpty) {
      candidateUrls.add(directUrl);
    }

    if (tournamentId.isNotEmpty) {
      final proofWk = 'tourn_proof_$tournamentId'.toLowerCase();
      for (final c in _cachedRewardClaims) {
        if ((c['week_key'] ?? '').toString().trim().toLowerCase() == proofWk) {
          final cUrl = extractProofImageUrlFromRow(c);
          if (cUrl.isNotEmpty) candidateUrls.add(cUrl);
        }
      }
    }

    for (final url in candidateUrls) {
      await deleteProofImageFromStorage(url);
    }

    if (tournamentId.isNotEmpty) {
      try {
        await client
            .from('tournaments')
            .update({'proof_url': null})
            .eq('id', tournamentId);
      } catch (_) {}
      try {
        var regQuery = client
            .from('tournament_registrations')
            .update({'proof_url': null})
            .eq('tournament_id', tournamentId);
        if (teamId.isNotEmpty) {
          regQuery = regQuery.eq('team_id', teamId);
        }
        await regQuery;
      } catch (_) {}
      try {
        await client
            .from('reward_claims')
            .update({'proof_image_url': null})
            .eq('week_key', 'tourn_proof_$tournamentId');
      } catch (_) {}
    }

    // Update cached tournaments & cached reward claims
    for (int i = 0; i < _cachedTournaments.length; i++) {
      if ((_cachedTournaments[i]['id'] ?? '').toString().trim() ==
          tournamentId) {
        _cachedTournaments[i] = {
          ..._cachedTournaments[i],
          'proof_url': null,
          'win_proof_url': null,
          'proof_image_url': null,
        };
      }
    }
    final String targetWk = 'tourn_proof_$tournamentId'.toLowerCase();
    for (int i = 0; i < _cachedRewardClaims.length; i++) {
      if ((_cachedRewardClaims[i]['week_key'] ?? '')
              .toString()
              .trim()
              .toLowerCase() ==
          targetWk) {
        _cachedRewardClaims[i] = {
          ..._cachedRewardClaims[i],
          'proof_image_url': null,
          'proof_url': null,
        };
      }
    }
    unawaited(_savePersistentTournClaims());
    if (!_rewardClaimsUpdateController.isClosed) {
      _rewardClaimsUpdateController.add(_cachedRewardClaims);
    }
  }

  /// Automatically removes proof images older than 24 hours (1 day) from Supabase Storage
  /// and clears their URL in `reward_claims` so user history and Supabase storage stay lightweight.
  static Future<void> cleanupExpiredProofImages24h(
    List<Map<String, dynamic>> claims,
  ) async {
    for (final claim in claims) {
      final String proofUrl = extractProofImageUrlFromRow(claim);
      if (proofUrl.isEmpty) continue;
      if (!isProofImageExpired24h(claim)) continue;

      final String claimId = (claim['id'] ?? '').toString().trim();
      final String claimCode = (claim['claim_code'] ?? '').toString().trim();
      final String dedupKey =
          claimId.isNotEmpty ? 'id:$claimId' : 'code:$claimCode|$proofUrl';
      if (_cleanedExpiredProofKeys.contains(dedupKey)) continue;
      _cleanedExpiredProofKeys.add(dedupKey);

      unawaited(deleteClaimProofImageOnly(claim));
    }
  }

  /// Deletes a single reward claim request (with or without an image), cleans up any attached proof image
  /// from Supabase Storage, and ALWAYS records/preserves the permanent tournament claim lock first so
  /// claimed/delivered tournament rewards can never be re-claimed.
  static Future<void> deleteRewardClaimRequest(
    Map<String, dynamic> claim,
  ) async {
    await batchDeleteRewardClaimRequests([claim]);
  }

  /// Batch deletes multiple reward claim requests (with or without attached images), removes any storage
  /// files in grouped batches, and ALWAYS records/preserves the permanent per-user per-tournament claim lock
  /// before deleting from `reward_claims`.
  static Future<int> batchDeleteRewardClaimRequests(
    List<Map<String, dynamic>> claims,
  ) async {
    if (claims.isEmpty) return 0;
    await _loadPersistentTournClaimsIfNeeded();

    final Set<String> candidateUrls = <String>{};
    final Set<String> allClaimIds = <String>{};
    final Set<String> allClaimIdsLower = <String>{};
    final Set<String> claimCodes = <String>{};
    final Set<String> claimCodesLower = <String>{};
    final Set<String> matchCompositeKeys = <String>{};
    final List<MapEntry<String, String>> userWeekPairs =
        <MapEntry<String, String>>[];
    final List<Future<void>> lockFutures = <Future<void>>[];

    for (final claim in claims) {
      for (final delKey in _claimDeletionKeysForRow(claim)) {
        _deletedRewardClaimIdentityKeys.add(delKey);
      }

      final String cWk = (claim['week_key'] ?? '').toString().trim();
      final String cBaseWk = cWk.isNotEmpty
          ? normalizeBaseTournamentWeekKey(cWk).trim()
          : '';
      final String cUid = (claim['user_id'] ?? '').toString().trim();
      final String cUidUuid = cUid.isNotEmpty ? toUuid(cUid) : '';
      final String cStatus =
          (claim['status'] ?? 'pending').toString().trim().toLowerCase();

      // CRITICAL: Record permanent tournament claim lock BEFORE deleting ANY tournament claim record
      // (even if status was 'unclaimed', 'pending', 'delivered', or 'rejected') so sync/wallet never re-seeds it!
      if (cUid.isNotEmpty &&
          cWk.toLowerCase().startsWith('tourn_') &&
          !cWk.toLowerCase().startsWith('tourn_proof_')) {
        final String lockStatus =
            (cStatus == 'delivered' || cStatus == 'completed')
                ? 'delivered'
                : 'deleted';
        final String rawPuid = (claim['player_uid'] ?? '').toString().trim();
        final String effectiveLockPuid = (rawPuid.isEmpty ||
                rawPuid.toUpperCase() == 'UNCLAIMED' ||
                rawPuid.toUpperCase() == 'N/A')
            ? 'DELETED_BY_ADMIN'
            : rawPuid;
        final int? sharePkr = int.tryParse(
          (claim['share_amount_pkr'] ?? claim['share_pkr'] ?? '').toString(),
        );
        recordPermanentTournamentClaimLockSync(
          userId: cUid,
          weekKey: cWk,
          gameName: (claim['game_name'] ?? '').toString().trim(),
          claimCode: (claim['claim_code'] ?? '').toString().trim(),
          teamId: (claim['team_id'] ?? '').toString().trim(),
          teamName: (claim['team_name'] ?? '').toString().trim(),
          playerUid: effectiveLockPuid,
          playerIgn: (claim['player_ign'] ?? '').toString().trim(),
          rewardLabel: (claim['reward_label'] ?? '').toString().trim(),
          shareAmountPkr: sharePkr,
          status: lockStatus,
          deliveredAt: (claim['delivered_at'] ?? '').toString().trim(),
          persistToPrefs: false,
        );
        lockFutures.add(
          recordPermanentTournamentClaimLock(
            userId: cUid,
            weekKey: cWk,
            gameName: (claim['game_name'] ?? '').toString().trim(),
            claimCode: (claim['claim_code'] ?? '').toString().trim(),
            teamId: (claim['team_id'] ?? '').toString().trim(),
            teamName: (claim['team_name'] ?? '').toString().trim(),
            playerUid: effectiveLockPuid,
            playerIgn: (claim['player_ign'] ?? '').toString().trim(),
            rewardLabel: (claim['reward_label'] ?? '').toString().trim(),
            shareAmountPkr: sharePkr,
            status: lockStatus,
            deliveredAt: (claim['delivered_at'] ?? '').toString().trim(),
          ),
        );
      }

      for (final k in const [
        'proof_image_url',
        'delivery_proof_url',
        'proof_url',
        'win_proof_url',
        'image_url',
        'screenshot_url',
      ]) {
        final v = (claim[k] ?? '').toString().trim();
        if (v.isNotEmpty && v.toLowerCase() != 'null') {
          candidateUrls.add(v);
        }
      }
      final extracted = extractProofImageUrlFromRow(claim);
      if (extracted.isNotEmpty) {
        candidateUrls.add(extracted);
      }

      final String claimId = (claim['id'] ?? '').toString().trim();
      final String claimCode = (claim['claim_code'] ?? '').toString().trim();
      if (claimId.isNotEmpty) {
        allClaimIds.add(claimId);
        allClaimIdsLower.add(claimId.toLowerCase());
      }
      if (claimCode.isNotEmpty) {
        claimCodes.add(claimCode);
        claimCodesLower.add(claimCode.toLowerCase());
      }
      if (cUid.isNotEmpty && cWk.isNotEmpty) {
        matchCompositeKeys.add('${cUid.toLowerCase()}|${cWk.toLowerCase()}');
        if (cUidUuid.isNotEmpty) {
          matchCompositeKeys
              .add('${cUidUuid.toLowerCase()}|${cWk.toLowerCase()}');
        }
        if (cBaseWk.isNotEmpty) {
          matchCompositeKeys
              .add('${cUid.toLowerCase()}|${cBaseWk.toLowerCase()}');
          if (cUidUuid.isNotEmpty) {
            matchCompositeKeys
                .add('${cUidUuid.toLowerCase()}|${cBaseWk.toLowerCase()}');
          }
        }
        userWeekPairs.add(
          MapEntry(cUidUuid.isNotEmpty ? cUidUuid : cUid, cWk),
        );
      }
    }

    // Update in-memory cache and broadcast immediately so UI deletes all items at once
    _cachedRewardClaims.removeWhere((c) {
      if (isRewardClaimDeletedInSession(c)) return true;
      final String id = (c['id'] ?? '').toString().trim().toLowerCase();
      final String code =
          (c['claim_code'] ?? '').toString().trim().toLowerCase();
      final String uid = (c['user_id'] ?? '').toString().trim().toLowerCase();
      final String uidUuid = uid.isNotEmpty ? toUuid(uid).toLowerCase() : '';
      final String wk = (c['week_key'] ?? '').toString().trim().toLowerCase();
      final String baseWk = wk.isNotEmpty
          ? normalizeBaseTournamentWeekKey(wk).toLowerCase()
          : '';
      if (id.isNotEmpty && allClaimIdsLower.contains(id)) return true;
      if (code.isNotEmpty && claimCodesLower.contains(code)) return true;
      if (uid.isNotEmpty && wk.isNotEmpty) {
        if (matchCompositeKeys.contains('$uid|$wk') ||
            (uidUuid.isNotEmpty &&
                matchCompositeKeys.contains('$uidUuid|$wk'))) {
          return true;
        }
      }
      if (uid.isNotEmpty && baseWk.isNotEmpty) {
        if (matchCompositeKeys.contains('$uid|$baseWk') ||
            (uidUuid.isNotEmpty &&
                matchCompositeKeys.contains('$uidUuid|$baseWk'))) {
          return true;
        }
      }
      return false;
    });

    _cacheTimestamps.removeWhere((k, _) => k.startsWith('reward_claims'));
    await _savePersistentTournClaims();
    if (!_rewardClaimsUpdateController.isClosed) {
      _rewardClaimsUpdateController.add(_cachedRewardClaims);
    }

    if (lockFutures.isNotEmpty) {
      await Future.wait(lockFutures);
    }

    final List<Future<void>> deleteTasks = <Future<void>>[];

    if (candidateUrls.isNotEmpty) {
      deleteTasks.add(
        batchDeleteProofImagesFromStorage(candidateUrls)
            .then((_) {})
            .catchError((_) {}),
      );
    }

    final Map<String, dynamic> softDeletePayload = <String, dynamic>{
      'player_uid': 'DELETED',
      'admin_note': 'DELETED_BY_ADMIN',
      'proof_image_url': null,
    };

    if (allClaimIds.isNotEmpty) {
      final List<String> idList = allClaimIds.toList();
      deleteTasks.add(() async {
        try {
          await client
              .from('reward_claims')
              .delete()
              .inFilter('id', idList);
        } catch (_) {}
        try {
          await client
              .from('reward_claims')
              .update(softDeletePayload)
              .inFilter('id', idList);
        } catch (_) {}
      }());
    }

    if (claimCodes.isNotEmpty) {
      final List<String> codeList = claimCodes.toList();
      deleteTasks.add(() async {
        try {
          await client
              .from('reward_claims')
              .delete()
              .inFilter('claim_code', codeList);
        } catch (_) {}
        try {
          await client
              .from('reward_claims')
              .update(softDeletePayload)
              .inFilter('claim_code', codeList);
        } catch (_) {}
      }());
    }

    for (final pair in userWeekPairs) {
      deleteTasks.add(() async {
        try {
          await client
              .from('reward_claims')
              .delete()
              .eq('user_id', pair.key)
              .eq('week_key', pair.value);
        } catch (_) {}
        try {
          await client
              .from('reward_claims')
              .update(softDeletePayload)
              .eq('user_id', pair.key)
              .eq('week_key', pair.value);
        } catch (_) {}
      }());
    }

    if (deleteTasks.isNotEmpty) {
      await Future.wait(deleteTasks);
    }

    return claims.length;
  }

  /// Deletes a single tournament win proof request (with or without an image), cleans up any proof image
  /// from Supabase Storage, resets `proof_status` to `'none'`, and removes its `tourn_proof_<tid>` entry.
  static Future<void> deleteTournamentWinProofRequest(
    Map<String, dynamic> tournament,
  ) async {
    await batchDeleteTournamentWinProofRequests([tournament]);
  }

  /// Batch deletes tournament win proof requests (with or without attached images), removes storage files,
  /// resets `proof_status` to `'none'`, and deletes `tourn_proof_<tid>` rows from `reward_claims`.
  static Future<int> batchDeleteTournamentWinProofRequests(
    List<Map<String, dynamic>> tournaments,
  ) async {
    if (tournaments.isEmpty) return 0;

    final Set<String> candidateUrls = <String>{};
    final Set<String> tournamentIds = <String>{};
    final Set<String> proofWeekKeys = <String>{};

    for (final tournament in tournaments) {
      final String tournamentId = (tournament['id'] ?? '').toString().trim();
      final directUrl = extractProofImageUrlFromRow(tournament);
      if (directUrl.isNotEmpty) {
        candidateUrls.add(directUrl);
      }
      if (tournamentId.isNotEmpty) {
        tournamentIds.add(tournamentId);
        final String wk = 'tourn_proof_$tournamentId';
        proofWeekKeys.add(wk);
        final String proofWkLower = wk.toLowerCase();
        _deletedRewardClaimIdentityKeys.add('proof_wk:$proofWkLower');
        for (final c in _cachedRewardClaims) {
          if ((c['week_key'] ?? '').toString().trim().toLowerCase() ==
              proofWkLower) {
            for (final delKey in _claimDeletionKeysForRow(c)) {
              _deletedRewardClaimIdentityKeys.add(delKey);
            }
            final cUrl = extractProofImageUrlFromRow(c);
            if (cUrl.isNotEmpty) candidateUrls.add(cUrl);
          }
        }
      }
    }

    for (int i = 0; i < _cachedTournaments.length; i++) {
      final String tid = (_cachedTournaments[i]['id'] ?? '').toString().trim();
      if (tournamentIds.contains(tid)) {
        _cachedTournaments[i] = {
          ..._cachedTournaments[i],
          'proof_url': null,
          'win_proof_url': null,
          'proof_image_url': null,
          'proof_status': 'none',
        };
      }
    }

    final Set<String> lowerProofKeys =
        proofWeekKeys.map((e) => e.toLowerCase()).toSet();
    _cachedRewardClaims.removeWhere((c) {
      final String wk =
          (c['week_key'] ?? '').toString().trim().toLowerCase();
      return lowerProofKeys.contains(wk);
    });

    _cacheTimestamps.removeWhere((k, _) => k.startsWith('reward_claims'));
    unawaited(_savePersistentTournClaims());
    if (!_rewardClaimsUpdateController.isClosed) {
      _rewardClaimsUpdateController.add(_cachedRewardClaims);
    }

    final List<Future<void>> tasks = <Future<void>>[];
    if (candidateUrls.isNotEmpty) {
      tasks.add(
        batchDeleteProofImagesFromStorage(candidateUrls)
            .then((_) {})
            .catchError((_) {}),
      );
    }

    if (tournamentIds.isNotEmpty) {
      tasks.add(() async {
        try {
          await client
              .from('tournaments')
              .update({'proof_url': null, 'proof_status': 'none'})
              .inFilter('id', tournamentIds.toList());
        } catch (_) {
          try {
            await client
                .from('tournaments')
                .update({'proof_url': null})
                .inFilter('id', tournamentIds.toList());
          } catch (_) {}
        }
      }());

      tasks.add(() async {
        try {
          await client
              .from('tournament_registrations')
              .update({'proof_url': null, 'proof_status': 'none'})
              .inFilter('tournament_id', tournamentIds.toList());
        } catch (_) {
          try {
            await client
                .from('tournament_registrations')
                .update({'proof_url': null})
                .inFilter('tournament_id', tournamentIds.toList());
          } catch (_) {}
        }
      }());

      tasks.add(() async {
        try {
          await client
              .from('reward_claims')
              .delete()
              .inFilter('week_key', proofWeekKeys.toList());
        } catch (_) {}
      }());
    }

    if (tasks.isNotEmpty) {
      await Future.wait(tasks);
    }

    return tournaments.length;
  }
}