// main.mjs — pdf2wechat glue（W3）：relay 消费者 + 数字菜单（5 操作定稿）+ Stirling 客户端
// 链路：any2wechat 桥（listen 收文件落盘 + relay 投递）→ 本进程（状态机 + Stirling 调用）
//   → 回程走桥 webhook（POST BRIDGE_WEBHOOK，files 字段推文件消息）→ 微信
// 设计纪律：
//   - relay 回调必须秒回（桥投递超时 5s + 重试 8 次）：先 200 受理，后台串行链处理（保序）
//   - 单收件人产品形态：桥已做 P-35 扫码者守卫，glue 不再做身份校验（同机回环，R 边界清晰）
//   - 拉取模式（协议 30 分钟 token 窗口）：一切处理由用户消息触发，无任何主动推送
//   - 交互=纯数字菜单（产品裁决 2026-12-25：不做指令语法层/配置码）；水印文字是唯一追问
// 环境变量：GLUE_PORT（默认 8899，与桥 relay URL 对齐）、BRIDGE_WEBHOOK（默认 127.0.0.1:8788/webhook）、
//           STIRLING_URL/STIRLING_USER/STIRLING_PASS（见 stirling.mjs）、GLUE_RESULT_DIR（默认 <glue>/data/results，
//           TTL 7 天自动清理）；缓冲状态持久化 data/state.json（重启不丢，路径失效项自动剔除）
import fs from "node:fs";
import http from "node:http";
import path from "node:path";
import url from "node:url";
import { extractText, mergePdfs, convertToWord, compressPdf, addWatermarkText } from "./stirling.mjs";

const PORT = Number(process.env.GLUE_PORT || 8899);
const WEBHOOK = process.env.BRIDGE_WEBHOOK || "http://127.0.0.1:8788/webhook";
const RESULT_DIR = process.env.GLUE_RESULT_DIR ||
  path.join(path.dirname(url.fileURLToPath(import.meta.url)), "data", "results");
const STATE_FILE = path.join(path.dirname(url.fileURLToPath(import.meta.url)), "data", "state.json");
const RESULT_TTL_MS = 7 * 24 * 3600_000; // 结果保留 7 天（GLUE_RESULT_TTL_DAYS 可调），启动+每小时清理

const MAX_BUFFER_FILES = 10;   // 合并缓冲上限
const TEXT_AS_MESSAGE = 1200;  // 提取文字 ≤ 此字符数直接发文本消息，否则落 txt 文件
const log = console;

// buffer: [{path, filename, size}]（桥已落盘 data/inbound/，这里只存引用）
// pending: 水印追问态 {filename}——非 null 时下一条文本 = 水印文字（数字菜单产品裁决下的唯一追问）
const state = { buffer: [], pending: null };

// ---------- 状态持久化（进程重启不丢缓冲；路径失效项自动剔除） ----------
function saveState() {
  try {
    fs.mkdirSync(path.dirname(STATE_FILE), { recursive: true });
    fs.writeFileSync(STATE_FILE, JSON.stringify({ buffer: state.buffer, pending: state.pending }));
  } catch (err) {
    log.error(`[glue] 状态持久化失败（忽略，不影响会话）: ${err.message}`);
  }
}

function restoreState() {
  try {
    const j = JSON.parse(fs.readFileSync(STATE_FILE, "utf-8"));
    state.buffer = (Array.isArray(j.buffer) ? j.buffer : []).filter((f) => f?.path && fs.existsSync(f.path));
    state.pending = j.pending ?? null;
    if (state.buffer.length) log.log(`[glue] 已恢复缓冲 ${state.buffer.length} 个文件`);
  } catch {
    state.buffer = []; state.pending = null; // 无状态文件 = 首次启动
  }
}

// ---------- 结果目录清理（TTL 7 天；启动 + 每小时） ----------
function cleanupResults() {
  try {
    if (!fs.existsSync(RESULT_DIR)) return;
    const now = Date.now();
    for (const f of fs.readdirSync(RESULT_DIR)) {
      const p = path.join(RESULT_DIR, f);
      try {
        if (now - fs.statSync(p).mtimeMs > RESULT_TTL_MS) fs.unlinkSync(p);
      } catch { /* 单文件失败不中断 */ }
    }
  } catch (err) {
    log.error(`[glue] 结果清理失败（忽略）: ${err.message}`);
  }
}

const mb = (n) => `${(n / 1024 / 1024).toFixed(1)}MB`;

// ---------- 回程：走桥 webhook ----------
function reply(content, files = []) {
  const body = JSON.stringify(files.length ? { content, files } : { content });
  const ac = new AbortController();
  const timer = setTimeout(() => ac.abort(), 15_000);
  fetch(WEBHOOK, { method: "POST", headers: { "Content-Type": "application/json" }, body, signal: ac.signal })
    .then(async (r) => {
      clearTimeout(timer);
      const j = await r.json().catch(() => ({}));
      log.log(`[glue] ← 回复已受理 HTTP ${r.status} (files=${files.length}) ${JSON.stringify(j)}`);
    })
    .catch((err) => { clearTimeout(timer); log.error(`[glue] ← 回复发送失败: ${err.message}`); });
}

// ---------- 菜单（W3 定稿：5 个核心操作 + 固定出口文案，数字菜单产品裁决） ----------
function menuText() {
  const exit = "──────────────\n更多功能请使用电脑访问完整版";
  if (!state.buffer.length) {
    return `📄 发送 PDF 文件给我即可开始（支持转 Word / 提取文字 / 合并 / 压缩 / 加水印）。\n${exit}`;
  }
  const list = state.buffer.map((f, i) => `  ${i + 1}. ${f.filename} (${mb(f.size)})`).join("\n");
  return `📄 当前文件（${state.buffer.length} 个）：\n${list}\n\n回复编号选择：\n` +
    `1️⃣ 转 Word（第 1 个文件）\n` +
    `2️⃣ 提取文字 → txt（第 1 个文件）\n` +
    `3️⃣ 合并全部 → 单个 PDF（≥2 个文件）\n` +
    `4️⃣ 压缩（第 1 个文件）\n` +
    `5️⃣ 加水印（第 1 个文件，稍后回复水印文字）\n\n` +
    `${exit}\n继续发文件 = 追加缓冲；发「清空」重新开始`;
}

// ---------- 操作（先 ack 后推送，长任务语义） ----------
function saveResult(buf, filename) {
  fs.mkdirSync(RESULT_DIR, { recursive: true });
  const p = path.join(RESULT_DIR, `${Date.now()}-${filename}`);
  fs.writeFileSync(p, buf);
  return p;
}

async function opWord(f) {
  reply(`⏳ 收到，正在转 Word（${f.filename}）… 2C 服务器上约需数十秒，请稍候`);
  const t0 = Date.now();
  const out = await convertToWord(f.path);
  const p = saveResult(out, f.filename.replace(/\.pdf$/i, "") + ".docx");
  reply(`✅ Word 转换完成（耗时 ${Math.round((Date.now() - t0) / 1000)}s）`, [{ path: p, filename: path.basename(p).replace(/^\d+-/, "") }]);
}

async function opText(f) {
  reply(`⏳ 收到，正在提取文字（${f.filename}）…`);
  const t0 = Date.now();
  const out = await extractText(f.path);
  const text = out.toString("utf-8").trim();
  if (!text) { reply(`⚠️ 未提取到文字（可能是纯扫描件，需要 OCR——本期未开通）`); return; }
  if (text.length <= TEXT_AS_MESSAGE) {
    reply(`✅ 文字提取完成（${text.length} 字符，耗时 ${Math.round((Date.now() - t0) / 1000)}s）：\n\n${text}`);
  } else {
    const p = saveResult(out, f.filename.replace(/\.pdf$/i, "") + ".txt");
    reply(`✅ 文字提取完成（${text.length} 字符，耗时 ${Math.round((Date.now() - t0) / 1000)}s），txt 见附件`, [{ path: p, filename: path.basename(p).replace(/^\d+-/, "") }]);
  }
}

async function opMerge() {
  if (state.buffer.length < 2) {
    reply(`合并需要 ≥2 个文件（当前 ${state.buffer.length} 个）。继续把 PDF 发给我即可追加，然后回复 3️⃣`);
    return;
  }
  const names = state.buffer.map((f) => f.filename).join(" + ");
  reply(`⏳ 收到，正在合并 ${state.buffer.length} 个文件…`);
  const t0 = Date.now();
  const out = await mergePdfs(state.buffer.map((f) => f.path));
  const p = saveResult(out, `merged-${state.buffer.length}files.pdf`);
  reply(`✅ 合并完成（${names}，耗时 ${Math.round((Date.now() - t0) / 1000)}s）`, [{ path: p, filename: path.basename(p).replace(/^\d+-/, "") }]);
}

async function opCompress(f) {
  reply(`⏳ 收到，正在压缩（${f.filename}）…`);
  const t0 = Date.now();
  const out = await compressPdf(f.path);
  const p = saveResult(out, f.filename.replace(/\.pdf$/i, "") + "-已压缩.pdf");
  const before = f.size, after = out.length;
  const pct = before ? Math.max(0, Math.round((1 - after / before) * 100)) : 0;
  reply(`✅ 压缩完成（耗时 ${Math.round((Date.now() - t0) / 1000)}s）：${mb(before)} → ${mb(after)}（省 ${pct}%）`, [{ path: p, filename: path.basename(p).replace(/^\d+-/, "") }]);
}

async function opWatermark(f, text) {
  reply(`⏳ 收到，正在加水印「${text.slice(0, 20)}」（${f.filename}）…`);
  const t0 = Date.now();
  const out = await addWatermarkText(f.path, text);
  const p = saveResult(out, f.filename.replace(/\.pdf$/i, "") + "-水印.pdf");
  reply(`✅ 水印完成（耗时 ${Math.round((Date.now() - t0) / 1000)}s）`, [{ path: p, filename: path.basename(p).replace(/^\d+-/, "") }]);
}

// ---------- relay 消息处理（串行链内执行） ----------
async function handle(msg) {
  const files = Array.isArray(msg.files) ? msg.files : [];
  const text = typeof msg.text === "string" ? msg.text.trim() : "";

  if (files.length) {
    state.pending = null; // 新文件打断未完成的追问（菜单重见后重新选）
    let added = 0;
    for (const f of files) {
      if (!f.path) {
        reply(`⚠️ 文件「${f.filename}」接收失败：${f.error || "未知错误"}\n${f.hint || "请重发一次。"}`);
        continue;
      }
      if (state.buffer.length >= MAX_BUFFER_FILES) { reply(`⚠️ 缓冲已满（${MAX_BUFFER_FILES} 个），发「清空」后重试`); break; }
      state.buffer.push(f);
      added++;
    }
    if (added) log.log(`[glue] +${added} 文件入缓冲（共 ${state.buffer.length}）`);
    if (added) saveState();
    reply(menuText());
    return;
  }

  if (!text) return;
  log.log(`[glue] 指令: "${text.slice(0, 40)}"${state.pending ? "（水印追问中）" : ""}`);

  if (/^(帮助|菜单|help|hi|你好)/i.test(text)) { reply(menuText()); return; }
  if (/^(清空|取消|重置|0)$/.test(text)) {
    state.buffer = []; state.pending = null; saveState();
    reply("已清空。发 PDF 开始新一轮。");
    return;
  }
  // 水印追问态：下一条文本 = 水印文字（唯一允许的非指令文本消费点）
  if (state.pending) {
    const f = state.pending;
    state.pending = null; saveState();
    await opWatermark(f, text);
    return;
  }
  if (!state.buffer.length) { reply(menuText()); return; }

  if (/^(1|转word|word)$/i.test(text)) { await opWord(state.buffer[0]); return; }
  if (/^(2|提取|文字|提取文字|txt)$/.test(text)) { await opText(state.buffer[0]); return; }
  if (/^(3|合并|merge)$/i.test(text)) { await opMerge(); return; }
  if (/^4$/.test(text)) { await opCompress(state.buffer[0]); return; }
  if (/^5$/.test(text)) {
    const f = state.buffer[0];
    state.pending = f; saveState();
    reply(`✏️ 请直接回复要加在「${f.filename}」上的水印文字（发「取消」返回菜单）`);
    return;
  }
  reply(`没看懂「${text.slice(0, 20)}」。回复「帮助」看菜单。`);
}

// ---------- relay 消费者 HTTP 服务 ----------
const MAX_BODY = 1_000_000;
let chain = Promise.resolve(); // 与桥 relay 的串行保序投递对齐：逐条处理

const server = http.createServer((req, res) => {
  if (req.method === "GET" && req.url === "/health") {
    res.writeHead(200, { "Content-Type": "application/json" });
    res.end(JSON.stringify({ ok: true, buffered: state.buffer.length }));
    return;
  }
  if (req.method === "POST") {
    let body = "";
    req.on("data", (c) => { body += c; if (body.length > MAX_BODY) req.destroy(); });
    req.on("end", () => {
      let msg = null;
      try { msg = JSON.parse(body); } catch { /* 非 JSON 忽略 */ }
      if (msg) {
        chain = chain.then(() => handle(msg).catch((err) => {
          log.error(`[glue] 处理失败: ${err.message}`);
          reply(`❌ 处理失败：${err.message}`);
        }));
      }
      res.writeHead(200, { "Content-Type": "application/json" });
      res.end('{"ok":true}');
    });
    return;
  }
  res.writeHead(404).end();
});

server.listen(PORT, "127.0.0.1", () => {
  restoreState();
  cleanupResults();
  setInterval(cleanupResults, 3600_000).unref();
  log.log("=== pdf2wechat glue（W3）===");
  log.log(`relay 消费: http://127.0.0.1:${PORT}/ （对齐桥 BRIDGE_RELAY_URL）`);
  log.log(`回程 webhook: ${WEBHOOK}`);
  log.log(`Stirling: ${process.env.STIRLING_URL || "http://127.0.0.1:8080"} 用户 ${process.env.STIRLING_USER || "easyadmin"}`);
  log.log(`结果目录: ${RESULT_DIR}（TTL 7 天自动清理）`);
  log.log(`状态文件: ${STATE_FILE}（缓冲持久化，重启不丢）`);
});
