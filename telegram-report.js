// =====================================================================
//  Ежедневный отчёт в Telegram: тендеры на разработку ПСД — только г. Ташкент.
//  Запускается в облаке GitHub (workflow telegram.yml) каждый день в 9:00 по Ташкенту.
//
//  Данные берутся из index.html (того же, что показывает сайт). Регион и район
//  определяются тем же кодом, что и на сайте: скрипт вырезает его из index.html,
//  поэтому отчёт и сайт всегда совпадают.
//
//  Нужны переменные окружения (секреты репозитория GitHub):
//    TELEGRAM_BOT_TOKEN — токен бота от @BotFather
//    TELEGRAM_CHAT_ID   — куда отправлять (можно несколько через запятую)
//  Без TELEGRAM_CHAT_ID скрипт пытается найти чат по последним сообщениям боту.
// =====================================================================
"use strict";
const fs = require("fs");
const path = require("path");

const SITE = "https://umidaisy08-ui.github.io/Tender/";
const TOKEN = (process.env.TELEGRAM_BOT_TOKEN || "").trim();
const DRY = process.argv.includes("--dry");   // --dry: только напечатать отчёт, не отправлять

// ---------- 1. Читаем данные и код нормализации из index.html ----------
const html = fs.readFileSync(path.join(__dirname, "index.html"), "utf8");
const metaM = html.match(/window\.TENDERS_META = (\{.*?\});\s*\n/);
const dataM = html.match(/window\.TENDERS = (.*);\s*\r?\n\/\/<\/DATA>/s);
if (!dataM) throw new Error("В index.html не найдены данные тендеров");
const META = metaM ? JSON.parse(metaM[1]) : {};
const DATA = JSON.parse(dataM[1]);

const a = html.indexOf("// ---------- Регионы");
const b = html.indexOf("// ---------- Форматирование");
if (a < 0 || b < a) throw new Error("В index.html не найден блок нормализации регионов");
// Выполняем тот же код, что и на сайте: он проставит каждой записи _region, _district, _deadline …
new Function("DATA", '"use strict";' + html.slice(a, b))(DATA);

// ---------- 2. Отбираем лоты г. Ташкента с открытым приёмом заявок ----------
const NOW = new Date();
const lots = DATA
  .filter(t => t._region === "tash_city")
  .filter(t => !t._deadline || t._deadline >= NOW)
  .sort((x, y) => (x._deadline || 8.64e15) - (y._deadline || 8.64e15));

// ---------- 3. Форматирование ----------
const SRC = { shaffof: "shaffofxarid.uz", etender: "etender.uzex.uz", xt: "xt-xarid.uz", xarid: "xarid.uzex.uz" };
const esc = s => String(s == null ? "" : s).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
const nf = new Intl.NumberFormat("ru-RU", { maximumFractionDigits: 0 });
const p2 = n => (n < 10 ? "0" : "") + n;
// время показываем по Ташкенту (UTC+5), независимо от часового пояса сервера
const tash = d => new Date(d.getTime() + (5 * 60 + d.getTimezoneOffset()) * 60000);
function fdate(d, time) {
  if (!d) return "—";
  const t = tash(d);
  return p2(t.getDate()) + "." + p2(t.getMonth() + 1) + "." + t.getFullYear() + (time ? " " + p2(t.getHours()) + ":" + p2(t.getMinutes()) : "");
}
function short(v) {
  if (!v) return "сумма не указана";
  if (v >= 1e9) return (v / 1e9).toFixed(2).replace(".", ",") + " млрд сум";
  if (v >= 1e6) return (v / 1e6).toFixed(1).replace(".", ",") + " млн сум";
  return nf.format(v) + " сум";
}
function daysLeft(d) {
  if (!d) return "";
  const h = (d - NOW) / 36e5;
  if (h < 24) return "⏰ менее суток";
  const n = Math.floor(h / 24);
  return "⏳ " + n + " " + (n % 10 === 1 && n % 100 !== 11 ? "день" : (n % 10 >= 2 && n % 10 <= 4 && (n % 100 < 10 || n % 100 >= 20)) ? "дня" : "дней");
}
const cut = (s, n) => { s = String(s || "").replace(/\s+/g, " ").trim(); return s.length > n ? s.slice(0, n - 1) + "…" : s; };

function lotText(t, i) {
  const rows = [];
  rows.push("<b>" + (i + 1) + ". " + esc(cut(t.title, 220)) + "</b>" + (t.kind === "related" ? " <i>(смежные работы)</i>" : ""));
  rows.push("💰 " + esc(short(t.cost)) + (t.cost ? " (" + nf.format(Math.round(t.cost)) + ")" : ""));
  rows.push("📅 Приём заявок до: <b>" + fdate(t._deadline, true) + "</b> " + daysLeft(t._deadline));
  if (t.customer) rows.push("🏢 " + esc(cut(t.customer, 120)) + (t.customerInn ? " · ИНН " + esc(t.customerInn) : ""));
  const cat = t.complexity ? "категория объекта " + t.complexity : (t.category || "");
  if (cat) rows.push("📋 " + esc(cut(cat, 150)));
  rows.push("🔗 <a href=\"" + esc(t.url) + "\">" + esc(SRC[t.src] || t.src) + (t.number ? " · № " + esc(t.number) : "") + "</a>");
  return rows.join("\n");
}

// Группировка по районам
const byDist = new Map();
lots.forEach(t => {
  const k = t._district || "Район не указан";
  if (!byDist.has(k)) byDist.set(k, []);
  byDist.get(k).push(t);
});
const dists = [...byDist.keys()].sort((x, y) => (x === "Район не указан") - (y === "Район не указан") || x.localeCompare(y, "ru"));

const total = lots.reduce((s, t) => s + (t.cost || 0), 0);
const soon = lots.filter(t => t._deadline && t._deadline - NOW < 3 * 864e5).length;
const gen = META.generatedAt ? META.generatedAt.replace("T", " ").slice(0, 16) : "—";

const head = [
  "📊 <b>Тендеры на разработку ПСД — г. Ташкент</b>",
  "Отчёт на " + fdate(NOW, true) + " (Ташкент)",
  "",
  "Открытых лотов: <b>" + lots.length + "</b>",
  "Общая стартовая сумма: <b>" + esc(short(total)) + "</b>",
  "Заканчиваются в ближайшие 3 дня: <b>" + soon + "</b>",
  "",
  dists.map(d => "• " + esc(d) + " — " + byDist.get(d).length).join("\n"),
  "",
  "Данные собраны: " + esc(gen) + " · <a href=\"" + SITE + "\">открыть сайт</a>"
].join("\n");

// ---------- 4. Разбиение на сообщения (лимит Telegram — 4096 символов) ----------
const LIMIT = 3800;
const messages = [lots.length ? head : head + "\n\nСегодня открытых лотов по г. Ташкенту нет."];
let cur = "", n = 0;
for (const d of dists) {
  let block = "\n\n📍 <b>" + esc(d) + "</b> (" + byDist.get(d).length + ")", has = false;
  for (const t of byDist.get(d)) {
    const lt = "\n\n" + lotText(t, n++);
    if ((cur + block + lt).length > LIMIT && (cur + (has ? block : "")).trim()) {
      if (has) { messages.push((cur + block).trim()); block = "📍 <b>" + esc(d) + "</b> (продолжение)"; }
      else messages.push(cur.trim());   // заголовок района переносим в следующее сообщение вместе с лотами
      cur = "";
    }
    block += lt; has = true;
  }
  cur += block;
}
if (cur.trim()) messages.push(cur.trim());

// ---------- 5. Отправка ----------
async function tg(method, body) {
  const r = await fetch("https://api.telegram.org/bot" + TOKEN + "/" + method, {
    method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body || {})
  });
  const j = await r.json();
  if (!j.ok) throw new Error("Telegram " + method + ": " + (j.description || r.status));
  return j.result;
}

(async () => {
  console.log("Лотов г. Ташкента: " + lots.length + ", сообщений: " + messages.length);
  if (DRY) { messages.forEach((m, i) => console.log("\n===== сообщение " + (i + 1) + " (" + m.length + " симв.) =====\n" + m)); return; }
  if (!TOKEN) throw new Error("Не задан секрет TELEGRAM_BOT_TOKEN");

  let chats = (process.env.TELEGRAM_CHAT_ID || "").split(/[,\s]+/).filter(Boolean);
  if (!chats.length) {
    const ups = await tg("getUpdates", { limit: 100 });
    chats = [...new Set(ups.map(u => (u.message || u.my_chat_member || {}).chat).filter(Boolean).map(c => String(c.id)))];
    if (!chats.length) throw new Error("Не задан TELEGRAM_CHAT_ID, и боту никто не писал. Отправьте боту /start.");
    console.log("Найдены чаты: " + chats.join(", ") + " — добавьте их в секрет TELEGRAM_CHAT_ID");
  }
  for (const chat of chats) {
    for (const m of messages) {
      await tg("sendMessage", { chat_id: chat, text: m, parse_mode: "HTML", disable_web_page_preview: true });
      await new Promise(r => setTimeout(r, 1100));   // не чаще 1 сообщения в секунду
    }
    console.log("Отправлено в чат " + chat + ": " + messages.length + " сообщ.");
  }
})().catch(e => { console.error(e.message); process.exit(1); });
