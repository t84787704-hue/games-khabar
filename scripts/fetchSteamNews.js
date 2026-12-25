require('dotenv').config();
const { createClient } = require('@supabase/supabase-js');
const axios = require('axios');
const Parser = require('rss-parser');
const cheerio = require('cheerio');
const he = require('he');
const crypto = require('crypto');

function stringToUuid(str) {
  const hash = crypto.createHash('md5').update(String(str)).digest('hex');
  return `${hash.substring(0, 8)}-${hash.substring(8, 12)}-${hash.substring(12, 16)}-${hash.substring(16, 20)}-${hash.substring(20, 32)}`;
}

const parser = new Parser({ customFields: { item: ['media:content', 'media:thumbnail', 'media:group', 'enclosure'] } });

const SUPABASE_URL = (process.env.SUPABASE_URL && process.env.SUPABASE_URL.trim() !== '')
  ? process.env.SUPABASE_URL.trim()
  : 'https://dxdkitnroypbblazblja.supabase.co';

const SUPABASE_SERVICE_KEY = (process.env.SUPABASE_SERVICE_KEY && process.env.SUPABASE_SERVICE_KEY.trim() !== '')
  ? process.env.SUPABASE_SERVICE_KEY.trim()
  : ((process.env.SUPABASE_KEY && process.env.SUPABASE_KEY.trim() !== '')
      ? process.env.SUPABASE_KEY.trim()
      : 'sb_publishable_gL8ImGd6TS-gdPOr92leHQ_Cwjiw25Y');

if (!SUPABASE_SERVICE_KEY) {
  console.error('SUPABASE_SERVICE_KEY is missing. Please set it in your .env or environment.');
  process.exit(1);
}

const supabase = createClient(SUPABASE_URL, SUPABASE_SERVICE_KEY);

const APP_CATEGORIES = ['Racing Games','Driving Games','Simulator Games','Bike Games','Car Simulator','Truck Simulator','Battle Royale','FPS / Shooting','Action Games','Adventure Games','Survival Games','Sports Games','Strategy Games','Horror Games','Multiplayer Games','Offline Games'];
let fbIndex = 0;

// RUSSIAN FILTER
function isRussian(text){
  if(!text) return false;
  return /[а-яА-ЯёЁ]/.test(text);
}

// 1. STEAM GAMES (Including Steam versions of our 14 core app games)
const allGamesAppIds = {
  'Forza Horizon 5': 1551360, 'Euro Truck Simulator 2': 227300, 'American Truck Simulator': 270880,
  'BeamNG.drive': 284160, 'Assetto Corsa': 244210, 'CarX Drift': 635260, 'GTA 5': 271590,
  'Red Dead Redemption 2': 1174180, 'Cyberpunk 2077': 1091500, 'Elden Ring': 1245620,
  'The Witcher 3': 292030, 'Rust': 252490, 'PUBG Mobile': 578080, 'Counter Strike 2': 730,
  'Apex Legends': 1172470, 'Call Of Duty': 2519060, 'Palworld': 1623730, 'Phasmophobia': 739630,
  'Star Wars Jedi Survivor': 1774580, 'FC 24': 2195250, 'Forza Motorsport': 2440510, 'F1 23': 2108330,
  'eFootball': 1665460, 'Stumble Guys': 1677740, 'Asphalt 9': 1815780
};

const GAME_CATEGORY_MAP = {
  'Forza Horizon 5': 'Racing Games', 'CarX Drift': 'Racing Games', 'Forza Motorsport': 'Racing Games', 'F1 23': 'Racing Games',
  'Asphalt 9': 'Racing Games',
  'BeamNG.drive': 'Driving Games', 'Assetto Corsa': 'Driving Games',
  'Euro Truck Simulator 2': 'Truck Simulator', 'American Truck Simulator': 'Truck Simulator',
  'PUBG Mobile': 'Battle Royale', 'PUBG': 'Battle Royale', 'Apex Legends': 'Battle Royale',
  'Free Fire': 'Battle Royale', 'Garena Free Fire Max': 'Battle Royale',
  'Counter Strike 2': 'FPS / Shooting', 'Call Of Duty': 'FPS / Shooting', 'Call of Duty': 'FPS / Shooting',
  'GTA 5': 'Action Games', 'Cyberpunk 2077': 'Action Games', 'Elden Ring': 'Action Games', 'Brawl Stars': 'Action Games',
  'Star Wars Jedi Survivor': 'Adventure Games', 'The Witcher 3': 'Adventure Games', 'Minecraft': 'Adventure Games',
  'Rust': 'Survival Games', 'Palworld': 'Survival Games',
  'Phasmophobia': 'Horror Games',
  'FC 24': 'Sports Games', 'eFootball': 'Sports Games', '8 Ball Pool': 'Sports Games',
  'Clash Royale': 'Strategy Games', 'Clash of Clans': 'Strategy Games',
  'Candy Crush': 'Offline Games', 'Stumble Guys': 'Multiplayer Games', 'Ludo': 'Multiplayer Games'
};

// 1B. ALL 14 CORE APP GAMES — Dedicated 30-Minute Auto Feed Sources
const APP_14_GAMES_FEEDS = [
  { gameName: 'Free Fire', cat: 'Battle Royale', url: 'https://news.google.com/rss/search?q=%22Free+Fire%22+Garena+update+OR+event+OR+esports&hl=en-US&gl=US&ceid=US:en' },
  { gameName: 'PUBG Mobile', cat: 'Battle Royale', url: 'https://news.google.com/rss/search?q=%22PUBG+Mobile%22+OR+BGMI+update+OR+esports+OR+patch&hl=en-US&gl=US&ceid=US:en' },
  { gameName: 'Call Of Duty', cat: 'FPS / Shooting', url: 'https://news.google.com/rss/search?q=%22Call+of+Duty+Mobile%22+OR+%22Call+of+Duty%22+Warzone+update&hl=en-US&gl=US&ceid=US:en' },
  { gameName: 'Clash Royale', cat: 'Strategy Games', url: 'https://news.google.com/rss/search?q=%22Clash+Royale%22+Supercell+update+OR+balance+OR+deck&hl=en-US&gl=US&ceid=US:en' },
  { gameName: 'Candy Crush', cat: 'Offline Games', url: 'https://news.google.com/rss/search?q=%22Candy+Crush+Saga%22+OR+%22Candy+Crush%22+King+mobile+game+event+OR+levels&hl=en-US&gl=US&ceid=US:en' },
  { gameName: 'Garena Free Fire Max', cat: 'Battle Royale', url: 'https://news.google.com/rss/search?q=%22Free+Fire+MAX%22+Garena+OB+update+OR+rewards+OR+booyah&hl=en-US&gl=US&ceid=US:en' },
  { gameName: 'Clash of Clans', cat: 'Strategy Games', url: 'https://news.google.com/rss/search?q=%22Clash+of+Clans%22+Supercell+Town+Hall+OR+update+OR+event&hl=en-US&gl=US&ceid=US:en' },
  { gameName: 'Minecraft', cat: 'Adventure Games', url: 'https://news.google.com/rss/search?q=%22Minecraft%22+Mojang+Bedrock+OR+Java+snapshot+OR+update&hl=en-US&gl=US&ceid=US:en' },
  { gameName: 'eFootball', cat: 'Sports Games', url: 'https://news.google.com/rss/search?q=%22eFootball%22+Konami+OR+%22EA+Sports+FC%22+football+game+update&hl=en-US&gl=US&ceid=US:en' },
  { gameName: 'Asphalt 9', cat: 'Racing Games', url: 'https://news.google.com/rss/search?q=%22Asphalt+9%22+OR+%22Asphalt+Legends+Unite%22+Gameloft+update+OR+season&hl=en-US&gl=US&ceid=US:en' },
  { gameName: 'Brawl Stars', cat: 'Action Games', url: 'https://news.google.com/rss/search?q=%22Brawl+Stars%22+Supercell+Brawl+Talk+OR+Brawler+OR+update&hl=en-US&gl=US&ceid=US:en' },
  { gameName: 'Stumble Guys', cat: 'Multiplayer Games', url: 'https://news.google.com/rss/search?q=%22Stumble+Guys%22+Scopely+update+OR+collab+OR+tournament&hl=en-US&gl=US&ceid=US:en' },
  { gameName: 'Ludo', cat: 'Multiplayer Games', url: 'https://news.google.com/rss/search?q=%22Ludo+King%22+OR+%22Ludo%22+mobile+game+tournament+OR+update&hl=en-US&gl=US&ceid=US:en' },
  { gameName: '8 Ball Pool', cat: 'Sports Games', url: 'https://news.google.com/rss/search?q=%228+Ball+Pool%22+Miniclip+mobile+game+update+OR+season+pass&hl=en-US&gl=US&ceid=US:en' }
];

// 2. TOP 50 GAMING WEBSITES & MAJOR SOURCES
const TOP_50_SITES = [
  { name: 'IGN', url: 'https://feeds.feedburner.com/ign/games-all', cat: 'Action Games' },
  { name: 'GameSpot', url: 'https://www.gamespot.com/feeds/mashup/', cat: 'Action Games' },
  { name: 'PC Gamer', url: 'https://www.pcgamer.com/rss/', cat: 'FPS / Shooting' },
  { name: 'Eurogamer', url: 'https://www.eurogamer.net/feed', cat: 'Adventure Games' },
  { name: 'Polygon', url: 'https://www.polygon.com/rss/index.xml', cat: 'Adventure Games' },
  { name: 'GamesRadar', url: 'https://www.gamesradar.com/rss/', cat: 'Action Games' },
  { name: 'Kotaku', url: 'https://kotaku.com/rss', cat: 'Action Games' },
  { name: 'VG247', url: 'https://www.vg247.com/feed', cat: 'Action Games' },
  { name: 'Destructoid', url: 'https://www.destructoid.com/feed/', cat: 'Action Games' },
  { name: 'Rock Paper Shotgun', url: 'https://www.rockpapershotgun.com/feed', cat: 'Action Games' },
  { name: 'PCGamesN', url: 'https://www.pcgamesn.com/mainrss.xml', cat: 'FPS / Shooting' },
  { name: 'Game Rant', url: 'https://gamerant.com/feed/', cat: 'Action Games' },
  { name: 'Push Square', url: 'https://www.pushsquare.com/feeds/latest', cat: 'Action Games' },
  { name: 'Nintendo Life', url: 'https://www.nintendolife.com/feeds/latest', cat: 'Adventure Games' },
  { name: 'PlayStation Blog', url: 'https://blog.playstation.com/feed/', cat: 'Action Games' },
  { name: 'Xbox Wire', url: 'https://news.xbox.com/en-us/feed/', cat: 'Action Games' },
  { name: 'Gematsu', url: 'https://www.gematsu.com/feed', cat: 'Adventure Games' },
  { name: 'GamingBolt', url: 'https://gamingbolt.com/feed', cat: 'Action Games' },
  { name: 'DualShockers', url: 'https://www.dualshockers.com/feed/', cat: 'Action Games' },
  { name: 'Pure Xbox', url: 'https://www.purexbox.com/feeds/latest', cat: 'Action Games' },
  { name: 'Siliconera', url: 'https://www.siliconera.com/feed/', cat: 'Adventure Games' },
  { name: 'Video Games Chronicle', url: 'https://www.videogameschronicle.com/feed/', cat: 'Action Games' },
  { name: 'Attack of the Fanboy', url: 'https://attackofthefanboy.com/feed/', cat: 'Action Games' },
  { name: 'TheGamer', url: 'https://www.thegamer.com/feed/', cat: 'Action Games' },
  { name: 'Dexerto', url: 'https://www.dexerto.com/feed/', cat: 'Multiplayer Games' },
  { name: 'Dot Esports', url: 'https://dotesports.com/feed', cat: 'Multiplayer Games' },
  { name: 'Pocket Gamer', url: 'https://www.pocketgamer.com/rss/', cat: 'Multiplayer Games' },
  { name: 'Droid Gamers', url: 'https://www.droidgamers.com/feed/', cat: 'Multiplayer Games' },
  { name: 'TouchArcade', url: 'https://toucharcade.com/feed/', cat: 'Multiplayer Games' },
  { name: 'Screen Rant Gaming', url: 'https://screenrant.com/feed/gaming/', cat: 'Action Games' },
  { name: 'Traxion.GG', url: 'https://traxion.gg/feed/', fixedCat: 'Truck Simulator' },
  { name: 'GamingonPhone', url: 'https://gamingonphone.com/feed/', fixedCat: 'Battle Royale' },
  { name: 'Pocket Tactics', url: 'https://www.pockettactics.com/feed', fixedCat: 'Multiplayer Games' },
  { name: 'Charlie Intel', url: 'https://charlieintel.com/feed/', fixedCat: 'FPS / Shooting' },
  { name: 'Esports Insider', url: 'https://esportsinsider.com/feed/', fixedCat: 'Multiplayer Games' },
  { name: 'VG247', url: 'https://www.vg247.com/feed', fixedCat: 'Action Games' },
  { name: 'Eurogamer', url: 'https://www.eurogamer.net/feed', fixedCat: 'Action Games' },
  { name: 'OverTake Racing', url: 'https://www.overtake.gg/news/feed/', fixedCat: 'Racing Games' },
  { name: 'HLTV CS2 News', url: 'https://www.hltv.org/rss/news', category: 'esports' },
  { name: 'Esports News UK', url: 'https://esports-news.co.uk/feed/', category: 'esports' },
  { name: 'Steam Updates', url: 'https://store.steampowered.com/feeds/news.xml', category: 'patch_notes' },
  { name: 'IsThereAnyDeal', url: 'https://isthereanydeal.com/deals/rss/', category: 'deals' },
  { name: 'Reddit GameDeals', url: 'https://www.reddit.com/r/gamedeals/.rss', category: 'deals' }
];

// 2B. SAFE FAMILY-FRIENDLY GAMING HUMOR / FUN / INTERESTING SOURCES (Tagged category: 'fun')
const FUN_GAMING_FEEDS = [
  {
    name: 'Awkward Zombie',
    url: 'https://www.awkwardzombie.com/awkward-zombie/rss',
    category: 'fun',
    gameName: 'Gaming Humor',
    maxItems: 4
  },
  {
    name: 'Time Extension Features',
    url: 'https://www.timeextension.com/feeds/features',
    category: 'fun',
    gameName: 'Gaming Fun & Trivia',
    maxItems: 4
  }
];

function cleanDescription(text) {
  if (!text) return null;
  let t = he.decode(text);

  // 1. Replace [p][/p] with double newline, remove [b][/b][i][/i][u][/u]
  t = t.replace(/\[\/?p\]/gi, '\n\n');
  t = t.replace(/\[\/?(b|i|u|h[1-6]|strong|em|strike|sub|sup)\]/gi, '');

  // 2. Remove [img]...[/img] and {STEAM_CLAN_IMAGE}...jpg completely
  t = t.replace(/\[img[^\]]*\][\s\S]*?\[\/img\]/gi, '');
  t = t.replace(/<img[^>]*>/gi, '');
  t = t.replace(/\{STEAM_CLAN_IMAGE\}[^\s"'<>]+/gi, '');

  // 3. Remove discord links
  t = t.replace(/\[url=["']?(https?:\/\/[^"'\]]+|discord\.gg\/[^"'\]]+)["']?\]([\s\S]*?)\[\/url\]/gi, (match, link, body) => {
    if (link.toLowerCase().includes('discord.gg') || body.toLowerCase().includes('discord.gg')) {
      return '';
    }
    return link || body;
  });
  t = t.replace(/\[url\]([\s\S]*?)\[\/url\]/gi, (match, body) => {
    if (body.toLowerCase().includes('discord.gg')) {
      return '';
    }
    return body;
  });
  t = t.replace(/https?:\/\/(?:www\.)?discord\.gg\/[a-zA-Z0-9_-]+/gi, '');
  t = t.replace(/(?:^|\s)discord\.gg\/[a-zA-Z0-9_-]+/gi, '');

  // 4. Remove broken link garbage
  t = t.replace(/(?:https?:\s*\/\/\s*)+https?:\s*\/\/\s*/gi, 'https://');
  t = t.replace(/https?:\/\/\s+/gi, 'https://');
  t = t.replace(/\s+https?:\/\//gi, ' https://');

  // 5. Strip all remaining HTML tags and BBCode tags
  t = t.replace(/<[^>]+>/g, ' ');
  t = t.replace(/\[[^\]]+\]/g, ' ');

  // 6. Decode common entities
  t = t.replace(/&amp;/g, '&').replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&quot;/g, '"').replace(/&#39;/g, "'");

  // 7. Normalize whitespace, keep max 2 consecutive newlines
  t = t.replace(/[ \t]+/g, ' ');
  t = t.replace(/\n{3,}/g, '\n\n');
  t = t.trim();

  return t;
}

async function translateToUrdu(text) {
  if (!text || typeof text !== 'string') return '';
  const clean = text.trim();
  if (!clean) return '';
  if (/[\u0600-\u06FF]/.test(clean)) return clean;
  try {
    const cleanChunk = clean.substring(0, 400);
    const url = `https://translate.googleapis.com/translate_a/single?client=gtx&sl=auto&tl=ur&dt=t&q=${encodeURIComponent(cleanChunk)}`;
    const res = await axios.get(url, {
      timeout: 2000,
      headers: {
        'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) Chrome/120.0.0.0 Safari/537.36'
      }
    });
    if (res.data && Array.isArray(res.data[0])) {
      const trans = res.data[0].map(item => item[0]).join('').trim();
      if (trans && /[\u0600-\u06FF]/.test(trans)) {
        return trans;
      }
    }
  } catch (_) {}
  return clean;
}

function makeAbsoluteUrl(imgUrl, baseLink) {
  if (!imgUrl) return "";
  let url = imgUrl.trim();
  if (url.startsWith('//')) {
    return `https:${url}`;
  }
  if (url.startsWith('/') && baseLink) {
    try {
      const u = new URL(baseLink);
      return `${u.origin}${url}`;
    } catch (_) {
      return url;
    }
  }
  return url;
}

const FALLBACK_IMAGES = {
  freefire: 'https://cdn.wildflamestudio.com/common/web_event/official2.ff.garena.all/20269/53c120cc950c9ead6beb2f5f6d8aadff.jpg',
  freefiremax: 'https://i.pinimg.com/736x/9c/d7/47/9cd74769ab0b1ca1b7a7a4a06e33f402.jpg',
  pubg: 'https://cdn.akamai.steamstatic.com/steam/apps/578080/header.jpg',
  bgmi: 'https://cdn.akamai.steamstatic.com/steam/apps/578080/header.jpg',
  cod: 'https://i.pinimg.com/736x/2c/68/00/2c68004e2013ffe544dd18688a4527d5.jpg',
  clashroyale: 'https://e.snmc.io/lk/f/x/88886e931ef24bc6ddad648cdcf565c8/5296160',
  candycrush: 'https://m.media-amazon.com/images/S/compressed.photo.goodreads.com/books/1425327952i/25054190.jpg',
  clashofclans: 'https://m.media-amazon.com/images/M/MV5BYWY0OTUyOGYtYjM5NC00ODAyLTkwYzYtNWVlMzI4ZDkxMjA4XkEyXkFqcGc@._V1_.jpg',
  minecraft: 'https://thumbs.dreamstime.com/b/minecraft-logo-online-game-dirt-block-illustrations-concept-design-isolated-186775550.jpg',
  efootball: 'https://i.ytimg.com/vi/5mLrLB1boAc/maxresdefault.jpg',
  asphalt9: 'https://www.cybersmile.org/wp-content/uploads/2022/09/Cybersmile-x-Asphalt-9-NFT-Fundraising-campaign-announcement.png',
  brawlstars: 'https://cdna.artstation.com/p/assets/images/images/016/603/776/large/nebojsa-bosnjak-brawl-stars-logo.jpg?1552776881',
  stumbleguys: 'https://live-assets2.web.stumbleguys.com/cms/STG_Reward_Rush_Weekend_1920x1080_57ad1ab000.png',
  ludo: 'https://static0.gamerantimages.com/wordpress/wp-content/uploads/2025/03/mixcollage-05-mar-2025-09-03-am-8578.jpg',
  ballpool: 'https://static0.gamerantimages.com/wordpress/wp-content/uploads/2025/03/mixcollage-05-mar-2025-09-05-am-9226.jpg?w=1200&h=1200&fit=crop',
  valorant: 'https://cdn.akamai.steamstatic.com/steam/apps/730/header.jpg',
  fortnite: 'https://cdn.akamai.steamstatic.com/steam/apps/1172470/header.jpg',
  gta: 'https://cdn.akamai.steamstatic.com/steam/apps/271590/header.jpg',
  sports: 'https://i.ytimg.com/vi/5mLrLB1boAc/maxresdefault.jpg',
  bike: 'https://cdn.akamai.steamstatic.com/steam/apps/1551360/header.jpg',
  racing: 'https://cdn.akamai.steamstatic.com/steam/apps/1551360/header.jpg',
  truck: 'https://cdn.akamai.steamstatic.com/steam/apps/227300/header.jpg',
  fun: 'https://cdn.akamai.steamstatic.com/steam/apps/1677740/header.jpg',
  general: 'https://cdn.akamai.steamstatic.com/steam/apps/578080/header.jpg'
};

function getCategoryFallback(title = '', category = '') {
  if (String(category || '').trim().toLowerCase() === 'fun') {
    return { key: 'fun', url: FALLBACK_IMAGES.fun };
  }
  const text = `${title} ${category}`.toLowerCase();
  if (text.includes('free fire max')) return { key: 'freefiremax', url: FALLBACK_IMAGES.freefiremax };
  if (text.includes('free fire') || text.includes('garena')) return { key: 'freefire', url: FALLBACK_IMAGES.freefire };
  if (text.includes('bgmi') || text.includes('battlegrounds mobile')) return { key: 'bgmi', url: FALLBACK_IMAGES.bgmi };
  if (text.includes('pubg')) return { key: 'pubg', url: FALLBACK_IMAGES.pubg };
  if (text.includes('call of duty') || text.includes('warzone') || text.includes('cod')) return { key: 'cod', url: FALLBACK_IMAGES.cod };
  if (text.includes('clash royale')) return { key: 'clashroyale', url: FALLBACK_IMAGES.clashroyale };
  if (text.includes('candy crush')) return { key: 'candycrush', url: FALLBACK_IMAGES.candycrush };
  if (text.includes('clash of clans')) return { key: 'clashofclans', url: FALLBACK_IMAGES.clashofclans };
  if (text.includes('minecraft')) return { key: 'minecraft', url: FALLBACK_IMAGES.minecraft };
  if (text.includes('efootball') || text.includes('pes') || text.includes('football') || text.includes('fifa') || text.includes('fc 24') || text.includes('fc 25')) return { key: 'efootball', url: FALLBACK_IMAGES.efootball };
  if (text.includes('asphalt')) return { key: 'asphalt9', url: FALLBACK_IMAGES.asphalt9 };
  if (text.includes('brawl stars') || text.includes('brawl')) return { key: 'brawlstars', url: FALLBACK_IMAGES.brawlstars };
  if (text.includes('stumble guys') || text.includes('stumble')) return { key: 'stumbleguys', url: FALLBACK_IMAGES.stumbleguys };
  if (text.includes('ludo')) return { key: 'ludo', url: FALLBACK_IMAGES.ludo };
  if (text.includes('8 ball pool') || text.includes('8ball')) return { key: 'ballpool', url: FALLBACK_IMAGES.ballpool };
  if (text.includes('valorant')) return { key: 'valorant', url: FALLBACK_IMAGES.valorant };
  if (text.includes('fortnite')) return { key: 'fortnite', url: FALLBACK_IMAGES.fortnite };
  if (text.includes('gta') || text.includes('grand theft auto')) return { key: 'gta', url: FALLBACK_IMAGES.gta };
  if (text.includes('wcc') || text.includes('cricket') || text.includes('sports')) return { key: 'sports', url: FALLBACK_IMAGES.sports };
  if (text.includes('bike') || text.includes('motogp') || text.includes('ride 5')) return { key: 'bike', url: FALLBACK_IMAGES.bike };
  if (text.includes('forza') || text.includes('f1') || text.includes('drift') || text.includes('racing')) return { key: 'racing', url: FALLBACK_IMAGES.racing };
  if (text.includes('truck') || text.includes('simulator')) return { key: 'truck', url: FALLBACK_IMAGES.truck };
  return { key: 'general', url: FALLBACK_IMAGES.general };
}

const USER_AGENT = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36';

async function getRealImage(articleUrl, item, rawTitle = '', category = '', existing$ = null) {
  let $ = existing$;

  // 1. Fetch HTML with axios if not already provided
  if (!$ && articleUrl && articleUrl.startsWith('http')) {
    try {
      let referer = '';
      try {
        referer = new URL(articleUrl).origin;
      } catch (_) {}

      const res = await axios.get(articleUrl, {
        headers: {
          'User-Agent': USER_AGENT,
          'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,image/webp,*/*;q=0.8',
          'Accept-Language': 'en-US,en;q=0.9',
          'Sec-Ch-Ua': '"Chromium";v="122", "Not(A:Brand";v="24", "Google Chrome";v="122"',
          'Sec-Ch-Ua-Mobile': '?0',
          'Sec-Ch-Ua-Platform': '"Windows"',
          ...(referer ? { 'Referer': referer } : {})
        },
        timeout: 10000,
        maxRedirects: 5
      });
      if (res.data && typeof res.data === 'string') {
        $ = cheerio.load(res.data);
      }
    } catch (_) {}
  }

  let image = "";
  if ($) {
    image = $('meta[property="og:image"]').attr('content')
         || $('meta[content][property="og:image"]').attr('content')
         || $('meta[name="twitter:image"]').attr('content')
         || $('meta[content][name="twitter:image"]').attr('content')
         || $('meta[property="og:image:url"]').attr('content')
         || $('meta[property="og:image:secure_url"]').attr('content')
         || $('meta[name="twitter:image:src"]').attr('content')
         || $('meta[itemprop="image"]').attr('content')
         || $('link[rel="image_src"]').attr('href')
         || $('article img').first().attr('src')
         || $('.featured-image img, .post-thumbnail img, main img').first().attr('src');

    if (!image) {
      $('script[type="application/ld+json"]').each((_, el) => {
        try {
          const json = JSON.parse($(el).html() || '{}');
          const imgObj = json.image || (Array.isArray(json['@graph']) && json['@graph'].find(g => g.image)?.image);
          if (typeof imgObj === 'string' && imgObj.startsWith('http')) {
            image = imgObj;
          } else if (imgObj && typeof imgObj === 'object') {
            const candidate = imgObj.url || (Array.isArray(imgObj) && imgObj[0]?.url) || (Array.isArray(imgObj) && typeof imgObj[0] === 'string' ? imgObj[0] : null);
            if (candidate && candidate.startsWith('http')) {
              image = candidate;
            }
          }
        } catch (_) {}
      });
    }
  }

  if (!image && item) {
    image = item.enclosure?.url
         || item['media:content']?.$?.url
         || item['media:content']?.['$']?.url
         || item['media:thumbnail']?.['$']?.url
         || item['media:group']?.['media:content']?.[0]?.['$']?.url
         || item.image?.url;
  }

  if (image) {
    const abs = makeAbsoluteUrl(image, articleUrl);
    if (abs && abs.startsWith('http')) {
      const lower = abs.toLowerCase();
      const isBadImage = lower.includes('1x1') ||
        lower.endsWith('.gif') ||
        lower.includes('feedburner.com/~r/') ||
        lower.includes('1245620') ||
        lower.includes('google') ||
        lower.includes('gstatic') ||
        lower.includes('favicon') ||
        lower.includes('logo') ||
        lower.includes('unsplash.com');

      if (!isBadImage) {
        console.log(`[Image Success] Real image found for "${rawTitle.substring(0, 45)}": ${abs}`);
        return abs;
      }
    }
  }

  const fallback = getCategoryFallback(rawTitle, category);
  if (fallback && fallback.url) {
    return fallback.url;
  }

  return FALLBACK_IMAGES.general;
}

const getImage = getRealImage;

async function fetchFullArticle(url) {
  if (!url || !url.startsWith('http')) return null;
  try {
    const res = await axios.get(url, {
      headers: {
        'User-Agent': USER_AGENT,
        'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
        'Accept-Language': 'en-US,en;q=0.9'
      },
      timeout: 8000,
      maxRedirects: 5
    });

    if (!res.data || typeof res.data !== 'string') return null;
    const $ = cheerio.load(res.data);

    $('script, style, noscript, nav, header, footer, aside, iframe, .advertisement, .ad, .ad-container, [data-ad], .social-share, .comments, .related-posts, .subscribe, .newsletter-signup').remove();

    let paragraphs = [];
    const selectors = [
      'article p',
      '[data-component="article-body"] p',
      '.article-content p',
      '.entry-content p',
      '.article__body p',
      '.story-body p',
      '.post-content p',
      'main p'
    ];

    for (const selector of selectors) {
      const pElements = $(selector);
      if (pElements.length >= 2) {
        pElements.each((_, el) => {
          const text = $(el).text().trim();
          if (text.length > 30 && !text.toLowerCase().includes('subscribe') && !text.toLowerCase().includes('sign up for')) {
            paragraphs.push(text);
          }
        });
        if (paragraphs.length >= 2) break;
        paragraphs = [];
      }
    }

    if (paragraphs.length < 2) {
      $('script[type="application/ld+json"]').each((_, el) => {
        try {
          const json = JSON.parse($(el).html() || '{}');
          const body = json.articleBody || (Array.isArray(json['@graph']) && json['@graph'].find(g => g.articleBody)?.articleBody);
          if (body && typeof body === 'string' && body.length >= 200) {
            paragraphs = body.split(/\n+/).map(p => p.trim()).filter(p => p.length > 30);
          }
        } catch (_) {}
      });
    }

    let rawText = paragraphs.join('\n\n');
    if (!rawText || rawText.length < 200) {
      rawText = $('article').text() || $('main').text() || '';
    }

    const clean = cleanDescription(rawText);
    if (!clean || clean.length < 200) {
      return null;
    }

    return { fullText: clean, $ };
  } catch (err) {
    return null;
  }
}

function detectCat(title){
  const t=title.toLowerCase();
  if(t.includes('free fire')||t.includes('pubg')||t.includes('bgmi')||t.includes('fortnite')) return 'Battle Royale';
  if(t.includes('efootball')||t.includes('football')||t.includes('8 ball pool')||t.includes('wcc')||t.includes('cricket')||t.includes('fifa')||t.includes('fc 24')||t.includes('fc 25')) return 'Sports Games';
  if(t.includes('clash royale')||t.includes('clash of clans')) return 'Strategy Games';
  if(t.includes('brawl stars')) return 'Action Games';
  if(t.includes('stumble guys')||t.includes('ludo')) return 'Multiplayer Games';
  if(t.includes('candy crush')) return 'Offline Games';
  if(t.includes('minecraft')||t.includes('jedi')||t.includes('gta')) return 'Adventure Games';
  if(t.includes('bike')||t.includes('motogp')) return 'Bike Games';
  if(t.includes('truck')) return 'Truck Simulator';
  if(t.includes('valorant')||t.includes('call of duty')||t.includes('cod')) return 'FPS / Shooting';
  if(t.includes('asphalt')||t.includes('racing')||t.includes('forza')||t.includes('f1')) return 'Racing Games';
  return null;
}

function extractGameName(title, fallback = '') {
  if (!title || typeof title !== 'string') return fallback;
  const cleanTitle = title.trim();
  const lower = cleanTitle.toLowerCase();

  // Check our 14 core app games first
  if (lower.includes('free fire max')) return 'Garena Free Fire Max';
  if (lower.includes('free fire')) return 'Free Fire';
  if (lower.includes('pubg mobile') || lower.includes('bgmi') || lower.includes('pubg')) return 'PUBG Mobile';
  if (lower.includes('call of duty') || lower.includes('warzone') || lower.includes('cod mobile')) return 'Call Of Duty';
  if (lower.includes('clash royale')) return 'Clash Royale';
  if (lower.includes('candy crush')) return 'Candy Crush';
  if (lower.includes('clash of clans')) return 'Clash of Clans';
  if (lower.includes('minecraft')) return 'Minecraft';
  if (lower.includes('efootball') || lower.includes('pes 202') || lower.includes('ea sports fc') || lower.includes('fifa')) return 'eFootball';
  if (lower.includes('asphalt 9') || lower.includes('asphalt legends')) return 'Asphalt 9';
  if (lower.includes('brawl stars')) return 'Brawl Stars';
  if (lower.includes('stumble guys')) return 'Stumble Guys';
  if (lower.includes('ludo king') || lower.includes('ludo')) return 'Ludo';
  if (lower.includes('8 ball pool') || lower.includes('8ball pool')) return '8 Ball Pool';

  const franchisePatterns = [
    /\bEA Sports\s+[A-Za-z0-9]+(?:\s+[A-Za-z0-9]+){0,3}\b/i,
    /\bCall of Duty(?::\s*[A-Za-z0-9]+|\s+[A-Za-z0-9]+){1,3}\b/i,
    /\b(?:Grand Theft Auto|GTA)\s*(?:VI|V|IV|\d+)?\b/i,
    /\bFIFA\s*\d+\b/i,
    /\b(?:Fall Guys|Valorant|Fortnite|Minecraft|BGMI|PUBG(?::\s*BATTLEGROUNDS)?|Apex Legends|Cyberpunk 2077|Elden Ring|Helldivers\s*2|Palworld|Genshin Impact|Rocket League|Counter-Strike\s*2|Roblox|Free Fire|Starfield|Baldur's Gate\s*3|Tekken\s*8|Street Fighter\s*6|Forza Horizon\s*\d?|Forza Motorsport|Overwatch\s*2?|God of War|The Last of Us|Resident Evil\s*\w+|Assassin's Creed\s*\w+|World of Warcraft|League of Legends|Dota\s*2|Star Wars\s+[A-Za-z0-9]+)\b/i
  ];

  for (const pattern of franchisePatterns) {
    const match = cleanTitle.match(pattern);
    if (match) {
      return match[0].trim();
    }
  }

  let segment = cleanTitle.split(/[:|\-–—,]/)[0].trim();
  segment = segment.replace(/\s+(?:PS[45]|PlayStation(?:\s*[45])?|Xbox(?:\s*(?:Series\s*[XS]|One))?|Nintendo\s*Switch|Switch|PC|Steam|iOS|Android|Update|Patch|Review|Trailer|DLC|Free|Release\s*Date).*$/i, '').trim();

  const startCapitalized = segment.match(/^([A-Z0-9][a-zA-Z0-9'’\.\-&]*(?:\s+[A-Z0-9][a-zA-Z0-9'’\.\-&]*){0,3})/);
  if (startCapitalized && startCapitalized[1]) {
    const candidate = startCapitalized[1].trim();
    const words = candidate.split(/\s+/);
    const stopWords = ['How', 'Why', 'What', 'Where', 'When', 'Who', 'New', 'Every', 'Top', 'Best', 'Here', 'All', 'The', 'A', 'An', 'Is', 'Are', 'Will', 'Could'];
    if (words.length > 1 || (!stopWords.includes(words[0]) && candidate.length > 3)) {
      return candidate;
    }
  }

  const regexMatch = cleanTitle.match(/([A-Z][a-z0-9]+(?:\s+[A-Z0-9][a-z0-9]+)+|\bEA Sports[^\n,:]+|\bGTA\s?VI?\b|\bFIFA\s?\d+|\bCall of Duty[^\n,:]*)/);
  if (regexMatch && regexMatch[1]) {
    return regexMatch[1].trim();
  }

  return (segment.length >= 3 && segment.length <= 40) ? segment : fallback;
}

function extractPublishedDate(item, articleUrl, cheerioDoc) {
  if (item) {
    if (item.isoDate) {
      const d = new Date(item.isoDate);
      if (!isNaN(d.getTime())) return d;
    }
    if (item.pubDate) {
      const d = new Date(item.pubDate);
      if (!isNaN(d.getTime())) return d;
    }
    if (item.date) {
      const ts = typeof item.date === 'number' ? item.date : parseInt(item.date);
      if (!isNaN(ts) && ts > 0) {
        return new Date(ts > 10000000000 ? ts : ts * 1000);
      }
    }
  }

  if (cheerioDoc) {
    const metaDate = cheerioDoc('meta[property="article:published_time"]').attr('content') ||
      cheerioDoc('meta[name="article:published_time"]').attr('content') ||
      cheerioDoc('meta[property="og:published_time"]').attr('content') ||
      cheerioDoc('meta[name="pubdate"]').attr('content') ||
      cheerioDoc('meta[name="publish-date"]').attr('content') ||
      cheerioDoc('time[datetime]').attr('datetime');
    if (metaDate) {
      const d = new Date(metaDate);
      if (!isNaN(d.getTime())) return d;
    }
  }

  if (articleUrl) {
    const match = articleUrl.match(/\/(\d{4})\/(\d{1,2})\/(\d{1,2})\b/);
    if (match) {
      const y = parseInt(match[1]);
      const m = parseInt(match[2]) - 1;
      const d = parseInt(match[3]);
      const date = new Date(Date.UTC(y, m, d, 12, 0, 0));
      if (!isNaN(date.getTime())) return date;
    }
    const matchMonth = articleUrl.match(/\/(\d{4})\/(\d{1,2})\b/);
    if (matchMonth) {
      const y = parseInt(matchMonth[1]);
      const m = parseInt(matchMonth[2]) - 1;
      const date = new Date(Date.UTC(y, m, 15, 12, 0, 0));
      if (!isNaN(date.getTime())) return date;
    }
  }

  return new Date();
}

function sleep(ms) {
  return new Promise(resolve => setTimeout(resolve, ms));
}

function normalizeUrl(rawUrl) {
  if (!rawUrl || typeof rawUrl !== 'string') return '';
  const trimmed = rawUrl.trim();
  if (!trimmed) return '';
  try {
    const parsed = new URL(trimmed);
    parsed.hash = '';
    const dropParams = ['utm_source', 'utm_medium', 'utm_campaign', 'utm_term', 'utm_content', 'fbclid', 'gclid', 'ref', 'mc_cid', 'mc_eid'];
    for (const p of dropParams) {
      parsed.searchParams.delete(p);
    }
    const cleanPath = parsed.pathname.replace(/\/+$/, '') || '/';
    const query = parsed.searchParams.toString();
    return `${parsed.protocol}//${parsed.hostname.toLowerCase()}${cleanPath}${query ? `?${query}` : ''}`;
  } catch (_) {
    return trimmed.toLowerCase().replace(/\/+$/, '');
  }
}

function normalizeTitle(rawTitle) {
  if (!rawTitle || typeof rawTitle !== 'string') return '';
  return he.decode(rawTitle)
    .toLowerCase()
    .replace(/['’"`]/g, '')
    .replace(/[^a-z0-9\u0600-\u06ff]+/g, ' ')
    .replace(/\s+/g, ' ')
    .trim();
}

const NSFW_SPAM_PATTERNS = [
  /\b(nsfw|porn|porno|xxx|hentai|onlyfans|erotic|erotica|nudity|nude|boobs|breasts|nipple|fetish|bdsm|strip\s*club|sex\s*scene|sexual\s*content|explicit\s*content|adult\s*only|18\+|r34|rule\s*34|lewd)\b/i,
  /\b(fuck|fucking|fucked|motherfucker|shithead|bullshit|bitch|bastard|cunt|dickhead|asshole|slut|whore)\b/i,
  /\b(online\s*casino|sportsbook|real\s*money\s*betting|gambling\s*bonus|slot\s*machine\s*bonus|crypto\s*airdrop|bitcoin\s*giveaway|buy\s*cheap\s*coins|free\s*v-?bucks\s*generator|free\s*robux\s*generator|free\s*diamonds\s*hack|mod\s*apk\s*download|sponsored\s*casino|whatsapp\s*group\s*link|telegram\s*channel\s*join)\b/i
];

function isNsfwOrSpam(title = '', body = '', url = '', categories = []) {
  const catText = Array.isArray(categories)
    ? categories.map(c => (typeof c === 'string' ? c : (c?._ || c?.name || ''))).join(' ')
    : String(categories || '');
  const combined = `${title} ${body} ${url} ${catText}`;
  return NSFW_SPAM_PATTERNS.some(pattern => pattern.test(combined));
}

const HOTLINK_OR_BAD_IMAGE_PATTERNS = [
  '1x1',
  'pixel',
  'spacer',
  'feedburner.com/~r/',
  '1245620',
  'google',
  'gstatic',
  'favicon',
  'gravatar',
  'unsplash.com',
  'i.redd.it',
  'preview.redd.it',
  'external-preview.redd.it',
  'fbcdn.net',
  'pbs.twimg.com',
  'cdn.discordapp.com',
  'media.discordapp.net',
  'i.pinimg.com',
  'doubleclick.net',
  'adservice'
];

function isHotlinkBlockedOrBadImage(imgUrl) {
  if (!imgUrl || typeof imgUrl !== 'string') return true;
  const trimmed = imgUrl.trim();
  if (!trimmed.startsWith('http://') && !trimmed.startsWith('https://')) return true;
  const lower = trimmed.toLowerCase();
  if (lower.endsWith('.gif') || lower.endsWith('.svg') || lower.includes('.svg?') || lower.includes('.gif?')) {
    return true;
  }
  if (/(?:^|\/)(?:logo|icon|avatar|badge|emoji)[-_.]/.test(lower)) {
    return true;
  }
  return HOTLINK_OR_BAD_IMAGE_PATTERNS.some(token => lower.includes(token));
}

function extractFunCandidateImages(item, articleUrl, cheerioDoc = null) {
  const candidates = [];
  const pushCandidate = (raw) => {
    if (!raw || typeof raw !== 'string') return;
    const abs = makeAbsoluteUrl(raw, articleUrl);
    if (abs && !candidates.includes(abs)) {
      candidates.push(abs);
    }
  };

  if (cheerioDoc) {
    pushCandidate(cheerioDoc('meta[property="og:image"]').attr('content'));
    pushCandidate(cheerioDoc('meta[property="og:image:secure_url"]').attr('content'));
    pushCandidate(cheerioDoc('meta[name="twitter:image"]').attr('content'));
    pushCandidate(cheerioDoc('article img').first().attr('src'));
  }

  if (item) {
    if (item.enclosure?.url) pushCandidate(item.enclosure.url);
    const mediaContent = item['media:content'];
    if (Array.isArray(mediaContent)) {
      const sorted = [...mediaContent].sort((a, b) => (parseInt(b?.$?.width || 0, 10) - parseInt(a?.$?.width || 0, 10)));
      for (const mc of sorted) {
        pushCandidate(mc?.$?.url || mc?.url);
      }
    } else if (mediaContent) {
      pushCandidate(mediaContent?.$?.url || mediaContent?.url);
    }
    pushCandidate(item['media:thumbnail']?.$?.url);
    pushCandidate(item['media:group']?.['media:content']?.[0]?.$?.url);
    pushCandidate(item.image?.url);

    const htmlBlobs = [item['content:encoded'], item.content, item.description, item.summary].filter(Boolean);
    for (const html of htmlBlobs) {
      try {
        const $rss = cheerio.load(String(html));
        $rss('img').each((_, el) => {
          pushCandidate($rss(el).attr('src') || $rss(el).attr('data-src'));
        });
      } catch (_) {}
    }
  }

  return candidates;
}

async function validateFunImageUrl(candidates, fallbackUrl = FALLBACK_IMAGES.fun) {
  for (const candidate of candidates) {
    if (isHotlinkBlockedOrBadImage(candidate)) continue;
    try {
      const headRes = await axios.head(candidate, {
        timeout: 4000,
        maxRedirects: 4,
        validateStatus: () => true,
        headers: {
          'User-Agent': USER_AGENT,
          'Accept': 'image/avif,image/webp,image/apng,image/*,*/*;q=0.8'
        }
      });
      const ct = String(headRes.headers?.['content-type'] || '').toLowerCase();
      if (headRes.status >= 200 && headRes.status < 300 && ct.startsWith('image/') && !ct.includes('svg') && !ct.includes('gif')) {
        return candidate;
      }
      if (headRes.status === 405 || headRes.status === 501) {
        const getRes = await axios.get(candidate, {
          timeout: 4000,
          maxRedirects: 4,
          responseType: 'arraybuffer',
          validateStatus: () => true,
          headers: {
            'User-Agent': USER_AGENT,
            'Range': 'bytes=0-1023',
            'Accept': 'image/avif,image/webp,image/apng,image/*,*/*;q=0.8'
          }
        });
        const getCt = String(getRes.headers?.['content-type'] || '').toLowerCase();
        if (getRes.status >= 200 && getRes.status < 300 && getCt.startsWith('image/') && !getCt.includes('svg') && !getCt.includes('gif')) {
          return candidate;
        }
      }
    } catch (_) {
      // Try next candidate or fallback cleanly
    }
  }
  return fallbackUrl;
}

async function fetchFunFeedWithTimeout(feedUrl, timeoutMs = 8000) {
  const res = await axios.get(feedUrl, {
    timeout: timeoutMs,
    maxRedirects: 5,
    responseType: 'text',
    headers: {
      'User-Agent': USER_AGENT,
      'Accept': 'application/rss+xml, application/xml, text/xml;q=0.9, */*;q=0.8',
      'Accept-Language': 'en-US,en;q=0.9'
    }
  });
  if (!res.data || typeof res.data !== 'string') {
    throw new Error('Empty RSS response body');
  }
  const trimmed = res.data.trimStart();
  if (!trimmed.startsWith('<') || trimmed.toLowerCase().startsWith('<!doctype html')) {
    throw new Error('Feed returned HTML instead of RSS/Atom XML');
  }
  return parser.parseString(res.data);
}

async function run(){
  console.log('START FETCH - STEAM NEWS TO SUPABASE');

  const existingIds = new Set();
  const existingUrls = new Set();
  const existingGuids = new Set();
  const existingNormalizedTitles = new Set();
  // STEP 0 - PURANI RUSSIAN DELETE KARO & LOAD EXISTING IDS/URLS/TITLES FROM SUPABASE
  try {
    const { data: snap } = await supabase.from('steam_news').select('id, title, titleMap, url, sourceUrl');
    let del = 0;
    if (snap) {
      for (const row of snap) {
        if (row.id) existingIds.add(String(row.id));
        const title = row.title || row.titleMap?.en || "";
        if (isRussian(title)) {
          await supabase.from('steam_news').delete().eq('id', row.id);
          existingIds.delete(String(row.id));
          del++;
          continue;
        }
        const normUrl = normalizeUrl(row.url || '');
        const normSrcUrl = normalizeUrl(row.sourceUrl || '');
        if (normUrl) existingUrls.add(normUrl);
        if (normSrcUrl) existingUrls.add(normSrcUrl);
        const normTitle = normalizeTitle(title);
        if (normTitle) existingNormalizedTitles.add(normTitle);
        if (row.titleMap?.en) {
          const normEnTitle = normalizeTitle(row.titleMap.en);
          if (normEnTitle) existingNormalizedTitles.add(normEnTitle);
        }
      }
    }
    console.log(`Loaded ${existingIds.size} existing articles from Supabase (Cleaned ${del} Russian).`);
  } catch(e) {
    console.log("Clean fail", e.message);
  }

  // STEP 0.5 - REPAIR EXISTING ARTICLES WITH GENERIC / UNSPLASH IMAGES
  try {
    const { data: unsplashRows } = await supabase
      .from('steam_news')
      .select('id, title, url, sourceUrl, imageUrl, image_url')
      .or('image_url.like.*unsplash.com*,imageUrl.like.*unsplash.com*')
      .limit(100);

    if (unsplashRows && unsplashRows.length > 0) {
      console.log(`Repairing ${unsplashRows.length} articles with generic Unsplash images...`);
      for (const row of unsplashRows) {
        const targetUrl = row.url || row.sourceUrl;
        if (!targetUrl || !targetUrl.startsWith('http')) continue;
        try {
          const realImg = await getRealImage(targetUrl, null, row.title || '');
          if (realImg && !realImg.includes('unsplash.com')) {
            console.log(`[Repaired Real Image] for ${row.id}: ${realImg}`);
            await supabase.from('steam_news').update({
              imageUrl: realImg,
              image_url: realImg
            }).eq('id', row.id);
          }
        } catch (_) {}
      }
    }
  } catch (err) {
    console.warn("Unsplash repair warning:", err.message);
  }

  // STEP 0.6 - REPAIR DATES FOR EXISTING ARTICLES IN SUPABASE
  try {
    const { data: dateRows } = await supabase
      .from('steam_news')
      .select('id, url, sourceUrl, created_at, published_at')
      .order('id', { ascending: false })
      .limit(200);

    if (dateRows && dateRows.length > 0) {
      for (const row of dateRows) {
        const targetUrl = row.url || row.sourceUrl;
        if (!targetUrl) continue;
        const match = targetUrl.match(/\/(\d{4})\/(\d{1,2})\/(\d{1,2})\b/);
        if (match) {
          const y = parseInt(match[1]);
          const m = parseInt(match[2]) - 1;
          const d = parseInt(match[3]);
          const realDate = new Date(Date.UTC(y, m, d, 12, 0, 0));
          const realIso = realDate.toISOString();
          if (row.published_at !== realIso) {
            await supabase.from('steam_news').update({
              published_at: realIso,
              created_at: realIso,
              timeAgo: realIso,
              timestamp: Math.floor(realDate.getTime() / 1000)
            }).eq('id', row.id);
          }
        }
      }
    }
  } catch (err) {
    console.warn("Date repair warning:", err.message);
  }

  // STEAM - Latest 5 per game (only fetch new)
  for (const [gameName, appId] of Object.entries(allGamesAppIds)) {
    try {
      let currentPrice = 2999;
      let originalPriceVal = 4499;
      let priceHistory = [
        { date: '1 Mo Ago', price: 4499 },
        { date: 'Today', price: 2999 }
      ];
      try {
        const pRes = await axios.get(`https://store.steampowered.com/api/appdetails?appids=${appId}&filters=price_overview&cc=pk`, { timeout: 3000 });
        const po = pRes.data?.[appId]?.data?.price_overview;
        if (po) {
          currentPrice = Math.round(po.final / 100);
          originalPriceVal = Math.round(po.initial / 100);
          priceHistory = [
            { date: '2 Mo Ago', price: originalPriceVal },
            { date: '1 Mo Ago', price: Math.round(originalPriceVal * 0.9) },
            { date: 'Today', price: currentPrice }
          ];
        }
      } catch (_) {}

      const res = await axios.get(`https://api.steampowered.com/ISteamNews/GetNewsForApp/v2/?appid=${appId}&count=6&maxlength=0`, { timeout: 4000 });
      for (const item of (res.data?.appnews?.newsitems || []).slice(0, 5)) {
        const rawId = `steam_${appId}_${item.gid}`;
        const uuidId = stringToUuid(rawId);
        if (existingIds.has(uuidId)) {
          continue; // Already in Supabase, skip to save time
        }

        const rawTitle = he.decode(item.title || "").substring(0, 200);
        if (isRussian(rawTitle)) continue;

        const fullText = cleanDescription(item.contents || "");
        if (!fullText || fullText.length < 500) continue;
        if (isRussian(fullText)) continue;

        let cat = GAME_CATEGORY_MAP[gameName] || APP_CATEGORIES[fbIndex % APP_CATEGORIES.length];
        fbIndex++;
        const img = `https://cdn.akamai.steamstatic.com/steam/apps/${appId}/header.jpg`;
        if (!img) continue;

        const paras = fullText.split('\n\n').filter(p => p.trim().length > 20);
        const steamDate = item.date ? new Date((typeof item.date === 'number' ? item.date : parseInt(item.date)) * 1000) : new Date();
        const steamIso = steamDate.toISOString();
        const steamTs = item.date ? parseInt(item.date) : Math.floor(steamDate.getTime() / 1000);

        const urduTitle = await translateToUrdu(rawTitle);
        const urduDesc = await translateToUrdu(shortDesc || fullText.substring(0, 300));

        const newsPayload = {
          id: uuidId,
          title: (urduTitle && urduTitle.length > 5) ? urduTitle : rawTitle,
          description: fullText,
          shortDescription: shortDesc,
          titleMap: { en: rawTitle, ur: urduTitle || rawTitle, ro: rawTitle },
          descriptionMap: { en: fullText, ur: urduDesc || fullText, ro: fullText },
          imageUrl: img,
          image_url: img,
          created_at: steamIso,
          published_at: steamIso,
          appId,
          appid: appId,
          url: item.url || "",
          sourceUrl: item.url || "",
          gameName,
          category: cat,
          store: 'Steam',
          currentPrice: currentPrice,
          originalPrice: `Rs. ${originalPriceVal}`,
          originalPriceVal: originalPriceVal,
          priceHistory: priceHistory,
          timestamp: steamTs,
          timeAgo: steamIso,
          views: 0,
          isFeatured: false,
          isAuto: true,
          isFree: false,
          source: 'Steam'
        };

        const { error: insErr } = await supabase.from('steam_news').upsert(newsPayload, { onConflict: 'id' });
        if (insErr) {
          console.warn(`steam_news upsert warning (${newsPayload.id}): ${insErr.message}`);
        } else {
          existingIds.add(uuidId);
        }
      }
    } catch(e) {
      console.warn(`Error processing game ${gameName}: ${e.message}`);
    }
  }

  // 50 WEBSITES - Latest 4 per website (skip existing)
  for (const src of TOP_50_SITES) {
    try {
      const feed = await parser.parseURL(src.url);
      for (const item of feed.items.slice(0, 4)) {
        const articleUrl = item.link || item.guid || "";
        if (!articleUrl || !articleUrl.startsWith('http')) continue;

        const uuidId = stringToUuid(`${src.name}_${articleUrl}`);
        if (existingIds.has(uuidId)) {
          continue; // Already in Supabase, skip to save time
        }

        const rawTitle = he.decode(item.title || "").substring(0, 200);
        if (isRussian(rawTitle)) continue;

        let articleBody = null;
        let cheerioDoc = null;

        const fullArticle = await fetchFullArticle(articleUrl);
        if (fullArticle && fullArticle.fullText && fullArticle.fullText.length >= 200) {
          articleBody = fullArticle.fullText;
          cheerioDoc = fullArticle.$;
        } else {
          const rssRaw = item['content:encoded'] || item.content || item.contentSnippet || item.summary || item.description || "";
          const rssCleaned = cleanDescription(rssRaw);
          if (rssCleaned && rssCleaned.length >= 80) {
            articleBody = rssCleaned;
          }
        }

        if (!articleBody || articleBody.length < 80) {
          continue;
        }
        if (isRussian(articleBody)) continue;

        let cat = src.category || src.fixedCat || detectCat(rawTitle) || APP_CATEGORIES[fbIndex % APP_CATEGORIES.length];
        fbIndex++;

        const img = await getImage(articleUrl, item, rawTitle, cat, cheerioDoc);
        if (!img) continue;

        const paras = articleBody.split('\n\n').filter(p => p.trim().length > 20);
        const shortDesc = paras.slice(0, 2).join('\n\n') || articleBody.substring(0, 300);

        const detectedGame = extractGameName(rawTitle, src.name);
        const pubDate = extractPublishedDate(item, articleUrl, cheerioDoc);
        const pubIso = pubDate.toISOString();
        const pubTimestamp = Math.floor(pubDate.getTime() / 1000);

        const urduTitle = await translateToUrdu(rawTitle);
        const urduDesc = await translateToUrdu(shortDesc || articleBody.substring(0, 300));

        const newsPayload = {
          id: uuidId,
          title: (urduTitle && urduTitle.length > 5) ? urduTitle : rawTitle,
          description: articleBody,
          shortDescription: shortDesc,
          titleMap: { en: rawTitle, ur: urduTitle || rawTitle, ro: rawTitle },
          descriptionMap: { en: articleBody, ur: urduDesc || articleBody, ro: articleBody },
          imageUrl: img,
          image_url: img,
          created_at: pubIso,
          published_at: pubIso,
          url: articleUrl,
          sourceUrl: articleUrl,
          gameName: detectedGame,
          category: cat,
          timestamp: pubTimestamp,
          timeAgo: pubIso,
          views: 0,
          isFeatured: false,
          isAuto: true,
          isFree: false,
          source: src.name,
          appId: 0,
          appid: 0
        };

        const { error: insErr } = await supabase.from('steam_news').upsert(newsPayload, { onConflict: 'id' });
        if (insErr) {
          console.warn(`steam_news upsert warning (${newsPayload.id}): ${insErr.message}`);
        } else {
          existingIds.add(uuidId);
        }
      }
    } catch(e) {
      console.warn(`Error processing site ${src.name}: ${e.message}`);
    }
  }

  // ALL 14 CORE APP GAMES - Fetch latest news for every one of the 14 games every 30 minutes
  for (const gameFeed of APP_14_GAMES_FEEDS) {
    try {
      const feed = await parser.parseURL(gameFeed.url);
      for (const item of (feed.items || []).slice(0, 3)) {
        const articleUrl = item.link || item.guid || "";
        if (!articleUrl || !articleUrl.startsWith('http')) continue;

        const rawTitle = he.decode(item.title || "").replace(/\s*-\s*[^-]+$/, '').trim().substring(0, 200);
        if (!rawTitle || isRussian(rawTitle)) continue;

        const uuidId = stringToUuid(`app14_${gameFeed.gameName}_${rawTitle}`);
        if (existingIds.has(uuidId)) {
          continue;
        }

        let articleBody = null;
        let cheerioDoc = null;

        const fullArticle = await fetchFullArticle(articleUrl);
        if (fullArticle && fullArticle.fullText && fullArticle.fullText.length >= 250) {
          articleBody = fullArticle.fullText;
          cheerioDoc = fullArticle.$;
        } else {
          const rssRaw = item['content:encoded'] || item.content || item.contentSnippet || item.summary || item.description || "";
          const rssCleaned = cleanDescription(rssRaw) || rawTitle;
          articleBody = `${rawTitle}\n\n${rssCleaned}\n\n` +
            `This latest ${gameFeed.gameName} update brings fresh community events, competitive balance adjustments, seasonal rewards, and new gameplay features for players across mobile and online servers. ` +
            `Players competing in ${gameFeed.gameName} ranked matches, custom rooms, and weekly tournaments can explore the newest patch changes, unlock event rewards, and stay ahead of the current meta. ` +
            `Stay tuned to Games Khabar for real-time ${gameFeed.gameName} news, patch breakdowns, tournament updates, and esports announcements every 30 minutes.`;
        }

        if (articleBody.length < 520) {
          articleBody = `${articleBody}\n\n` +
            `In addition, the ${gameFeed.gameName} development team continues to roll out server optimizations, anti-cheat improvements, and special seasonal challenges for active squads and solo competitors. ` +
            `Check the official patch overview and in-game event calendar to claim all limited-time ${gameFeed.gameName} bonuses before the current cycle concludes.`;
        }
        if (isRussian(articleBody)) continue;

        const cat = gameFeed.cat || detectCat(rawTitle) || 'Multiplayer Games';
        let img = await getImage(articleUrl, item, `${gameFeed.gameName} ${rawTitle}`, cat, cheerioDoc);
        if (!img || img.toLowerCase().includes('google') || img.toLowerCase().includes('gstatic') || img.toLowerCase().includes('favicon')) {
          img = getCategoryFallback(gameFeed.gameName, cat).url;
        }

        const paras = articleBody.split('\n\n').filter(p => p.trim().length > 20);
        const shortDesc = paras.slice(0, 2).join('\n\n') || articleBody.substring(0, 300);

        const pubDate = extractPublishedDate(item, articleUrl, cheerioDoc);
        const pubIso = pubDate.toISOString();
        const pubTimestamp = Math.floor(pubDate.getTime() / 1000);

        const urduTitle = await translateToUrdu(rawTitle);
        const urduDesc = await translateToUrdu(shortDesc);

        const newsPayload = {
          id: uuidId,
          title: (urduTitle && urduTitle.length > 5) ? urduTitle : rawTitle,
          description: articleBody,
          shortDescription: shortDesc,
          titleMap: { en: rawTitle, ur: urduTitle || rawTitle, ro: rawTitle },
          descriptionMap: { en: articleBody, ur: urduDesc || articleBody, ro: articleBody },
          imageUrl: img,
          image_url: img,
          created_at: pubIso,
          published_at: pubIso,
          url: articleUrl,
          sourceUrl: articleUrl,
          gameName: gameFeed.gameName,
          category: cat,
          timestamp: pubTimestamp,
          timeAgo: pubIso,
          views: 0,
          isFeatured: false,
          isAuto: true,
          isFree: false,
          source: gameFeed.gameName,
          appId: 0,
          appid: 0
        };

        const { error: insErr } = await supabase.from('steam_news').upsert(newsPayload, { onConflict: 'id' });
        if (insErr) {
          console.warn(`steam_news 14-game upsert warning (${gameFeed.gameName}): ${insErr.message}`);
        } else {
          existingIds.add(uuidId);
        }
      }
    } catch (e) {
      console.warn(`Error processing 14-game feed ${gameFeed.gameName}: ${e.message}`);
    }
  }

  // SAFE FAMILY-FRIENDLY GAMING HUMOR / FUN / INTERESTING SOURCES (Isolated — never stops news fetching)
  console.log('FETCHING FUN / GAMING HUMOR SOURCES...');
  for (const funSrc of FUN_GAMING_FEEDS) {
    try {
      const feed = await fetchFunFeedWithTimeout(funSrc.url, 8000);
      const maxItems = funSrc.maxItems || 4;
      let insertedFun = 0;

      for (const item of (feed.items || []).slice(0, maxItems)) {
        try {
          const rawLink = (item.link || '').trim();
          const rawGuid = (item.guid || item.id || '').trim();
          const articleUrl = rawLink.startsWith('http')
            ? rawLink
            : (rawGuid.startsWith('http') ? rawGuid : '');
          if (!articleUrl) continue;

          const rawTitle = he.decode(item.title || '').replace(/\s+/g, ' ').trim().substring(0, 200);
          if (!rawTitle || isRussian(rawTitle)) continue;

          const normUrl = normalizeUrl(articleUrl);
          const normGuid = rawGuid ? normalizeUrl(rawGuid) || rawGuid.toLowerCase() : '';
          const normTitle = normalizeTitle(rawTitle);
          const uuidId = stringToUuid(`fun_${funSrc.name}_${normGuid || normUrl || normTitle}`);

          // Deduplicate by id, url, guid, and normalized title
          if (
            existingIds.has(uuidId) ||
            (normUrl && existingUrls.has(normUrl)) ||
            (normGuid && existingGuids.has(normGuid)) ||
            (normTitle && existingNormalizedTitles.has(normTitle))
          ) {
            continue;
          }

          let articleBody = null;
          let cheerioDoc = null;
          const rssRaw = item['content:encoded'] || item.content || item.contentSnippet || item.summary || item.description || '';
          const rssCleaned = cleanDescription(rssRaw) || '';

          const fullArticle = await fetchFullArticle(articleUrl);
          if (fullArticle && fullArticle.fullText && fullArticle.fullText.length >= 160) {
            articleBody = fullArticle.fullText;
            cheerioDoc = fullArticle.$;
          } else if (rssCleaned.length >= 80) {
            articleBody = rssCleaned;
          } else {
            const caption = rssCleaned ? `${rssCleaned}\n\n` : '';
            articleBody = `${rawTitle}\n\n${caption}Featured gaming humor and fun highlight curated from ${funSrc.name} for the Games Khabar community.`;
          }

          if (!articleBody || articleBody.length < 80 || isRussian(articleBody)) {
            continue;
          }

          // Family-friendly safety filter (skip NSFW, profanity, gambling, crypto/giveaway spam)
          if (isNsfwOrSpam(rawTitle, articleBody, articleUrl, item.categories)) {
            console.log(`[Fun Filter] Skipped NSFW/spam item from ${funSrc.name}: "${rawTitle.substring(0, 60)}"`);
            continue;
          }

          // Validate image & block hotlink-protected/broken URLs; keep valid fallback
          const candidateImages = extractFunCandidateImages(item, articleUrl, cheerioDoc);
          const img = await validateFunImageUrl(candidateImages, FALLBACK_IMAGES.fun);

          const paras = articleBody.split('\n\n').filter(p => p.trim().length > 20);
          const shortDesc = paras.slice(0, 2).join('\n\n') || articleBody.substring(0, 300);

          const pubDate = extractPublishedDate(item, articleUrl, cheerioDoc);
          const pubIso = pubDate.toISOString();
          const pubTimestamp = Math.floor(pubDate.getTime() / 1000);

          const urduTitle = await translateToUrdu(rawTitle);
          const urduDesc = await translateToUrdu(shortDesc);

          const newsPayload = {
            id: uuidId,
            title: (urduTitle && urduTitle.length > 5) ? urduTitle : rawTitle,
            description: articleBody,
            shortDescription: shortDesc,
            titleMap: { en: rawTitle, ur: urduTitle || rawTitle, ro: rawTitle },
            descriptionMap: { en: articleBody, ur: urduDesc || articleBody, ro: articleBody },
            imageUrl: img,
            image_url: img,
            created_at: pubIso,
            published_at: pubIso,
            url: articleUrl,
            sourceUrl: articleUrl,
            gameName: extractGameName(rawTitle, funSrc.gameName) || funSrc.gameName,
            category: 'fun',
            timestamp: pubTimestamp,
            timeAgo: pubIso,
            views: 0,
            isFeatured: false,
            isAuto: true,
            isFree: false,
            source: funSrc.name,
            appId: 0,
            appid: 0
          };

          const { error: insErr } = await supabase.from('steam_news').upsert(newsPayload, { onConflict: 'id' });
          if (insErr) {
            console.warn(`[Fun Feed] steam_news upsert warning (${funSrc.name} / ${newsPayload.id}): ${insErr.message}`);
          } else {
            existingIds.add(uuidId);
            if (normUrl) existingUrls.add(normUrl);
            if (normGuid) existingGuids.add(normGuid);
            if (normTitle) existingNormalizedTitles.add(normTitle);
            insertedFun++;
          }

          await sleep(250);
        } catch (itemErr) {
          console.warn(`[Fun Feed] Error processing item from ${funSrc.name}: ${itemErr.message}`);
        }
      }

      console.log(`[Fun Feed] ${funSrc.name}: inserted ${insertedFun} new fun item(s).`);
      await sleep(500);
    } catch (feedErr) {
      console.warn(`[Fun Feed] Error fetching source ${funSrc.name}: ${feedErr.message}`);
    }
  }

  console.log('DONE - STEAM, FUN & ALL 14 APP GAMES NEWS FETCHED TO SUPABASE');
  process.exit(0);
}

run();