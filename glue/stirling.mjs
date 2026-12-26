// stirling.mjs — Stirling-PDF API 客户端（W2 glue，零依赖）
// 实测锚点（2026-12-25，Stirling latest @ 127.0.0.1:8080）：
//   - POST /api/v1/auth/login {username,password} → {user, session:{access_token, expires_in}}
//     （注意：token 在 session.access_token，前项目 HANDOFF 记载为裸 token 字段，以实测为准）
//   - POST /api/v1/convert/pdf/text：multipart fileInput + outputFormat=txt（**缺 outputFormat 静默空 400**，前项目实测坑）
//   - POST /api/v1/convert/pdf/word：multipart fileInput → docx 字节
//   - POST /api/v1/general/merge-pdfs：multipart fileInput×N → 合并 PDF 字节（**不是 /merge/pdfs**，api-docs 实查）
//   - 转换端点直接把结果文件作为响应体返回（非 JSON）；出错时为 JSON/文本
import fs from "node:fs";
import crypto from "node:crypto";

const BASE = (process.env.STIRLING_URL || "http://127.0.0.1:8080").replace(/\/$/, "");
const USER = process.env.STIRLING_USER || "easyadmin";
const PASS = process.env.STIRLING_PASS || "";
const TIMEOUT_MS = 180_000; // LibreOffice 转换在 2C2G 上可能数十秒，给足余量

let token = null;
let tokenExpiresAt = 0;

async function apiFetch(path, { method = "GET", headers = {}, body, label, timeoutMs = TIMEOUT_MS } = {}) {
  const ac = new AbortController();
  const timer = setTimeout(() => ac.abort(), timeoutMs);
  try {
    const resp = await fetch(`${BASE}${path}`, { method, headers, body, signal: ac.signal });
    return resp;
  } finally {
    clearTimeout(timer);
  }
}

async function ensureToken() {
  if (token && Date.now() < tokenExpiresAt) return token;
  if (!PASS) throw new Error("STIRLING_PASS 未配置");
  const resp = await apiFetch("/api/v1/auth/login", {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ username: USER, password: PASS }),
    label: "login",
    timeoutMs: 15_000,
  });
  if (!resp.ok) throw new Error(`Stirling 登录失败 HTTP ${resp.status}`);
  const j = await resp.json();
  token = j?.session?.access_token;
  if (!token) throw new Error("Stirling 登录响应缺 session.access_token");
  // 提前 60s 刷新，避免临界过期
  tokenExpiresAt = Date.now() + (Number(j?.session?.expires_in || 86400) - 60) * 1000;
  return token;
}

/** 手工构造 multipart/form-data（零依赖；Stirling 字段名固定 fileInput）。
 * 带 filename 的部件 = 文件；不带 filename = 普通表单字段（Spring 按 filename 有无区分，
 * W2 E2E 踩中：outputFormat 若带 filename 会被当 MultipartFile 拒收 → 400 Validation failed） */
function multipart(parts) {
  const boundary = `----pdf2wechat-${crypto.randomBytes(12).toString("hex")}`;
  const chunks = [];
  for (const p of parts) {
    const head = p.filename
      ? `--${boundary}\r\nContent-Disposition: form-data; name="${p.name}"; filename="${p.filename}"\r\n` +
        `Content-Type: ${p.contentType}\r\n\r\n`
      : `--${boundary}\r\nContent-Disposition: form-data; name="${p.name}"\r\n\r\n`;
    chunks.push(Buffer.from(head));
    chunks.push(p.data);
    chunks.push(Buffer.from("\r\n"));
  }
  chunks.push(Buffer.from(`--${boundary}--\r\n`));
  return { contentType: `multipart/form-data; boundary=${boundary}`, body: Buffer.concat(chunks) };
}

/** 带鉴权地调用一个转换端点，返回结果字节 Buffer；失败抛错（带响应摘要） */
async function convertEndpoint(endpoint, parts, label) {
  const t = await ensureToken();
  const { contentType, body } = multipart(parts);
  const resp = await apiFetch(endpoint, {
    method: "POST",
    headers: { Authorization: `Bearer ${t}`, "Content-Type": contentType },
    body,
    label,
  });
  if (!resp.ok) {
    const text = await resp.text().catch(() => "");
    throw new Error(`Stirling ${endpoint} HTTP ${resp.status}: ${text.slice(0, 200)}`);
  }
  const buf = Buffer.from(await resp.arrayBuffer());
  if (!buf.length) throw new Error(`Stirling ${endpoint} 返回空结果`);
  return buf;
}

const filePart = (filePath, extra = []) => {
  const filename = filePath.split(/[\\/]/).pop();
  return [...extra, { name: "fileInput", filename, contentType: "application/pdf", data: fs.readFileSync(filePath) }];
};

/** PDF → TXT（outputFormat=txt 必带，见文件头坑注；普通字段形态，不带 filename） */
export function extractText(filePath) {
  return convertEndpoint("/api/v1/convert/pdf/text", [
    { name: "fileInput", filename: filePath.split(/[\\/]/).pop(), contentType: "application/pdf", data: fs.readFileSync(filePath) },
    { name: "outputFormat", data: Buffer.from("txt") },
  ], "extractText");
}

/** PDF → Word(docx) */
export function convertToWord(filePath) {
  return convertEndpoint("/api/v1/convert/pdf/word", filePart(filePath), "convertToWord");
}

/** 多个 PDF 合并为一个（fileInput 重复字段） */
export function mergePdfs(paths) {
  const parts = paths.flatMap((p) => [{ name: "fileInput", filename: p.split(/[\\/]/).pop(), contentType: "application/pdf", data: fs.readFileSync(p) }]);
  return convertEndpoint("/api/v1/general/merge-pdfs", parts, "mergePdfs");
}

/** PDF 压缩/优化（W3；optimizeLevel 1 最轻-9 最强，默认 5 平衡档） */
export function compressPdf(filePath) {
  return convertEndpoint("/api/v1/misc/compress-pdf", [
    { name: "fileInput", filename: filePath.split(/[\\/]/).pop(), contentType: "application/pdf", data: fs.readFileSync(filePath) },
    { name: "optimizeLevel", data: Buffer.from("5") },
  ], "compressPdf");
}

/** 文字水印（W3；默认 36 号 45° 斜排 50% 不透明度；CJK 文本自动切 chinese 字体脚本，
 * api-docs enum: roman/arabic/japanese/korean/chinese/thai，默认 roman 只覆盖拉丁） */
export function addWatermarkText(filePath, text) {
  const isCjk = /[\u3400-\u4dbf\u4e00-\u9fff\uf900-\ufaff]/.test(text);
  return convertEndpoint("/api/v1/security/add-watermark", [
    { name: "fileInput", filename: filePath.split(/[\\/]/).pop(), contentType: "application/pdf", data: fs.readFileSync(filePath) },
    { name: "watermarkType", data: Buffer.from("text") },
    { name: "watermarkText", data: Buffer.from(text, "utf-8") },
    { name: "alphabet", data: Buffer.from(isCjk ? "chinese" : "roman") },
    { name: "fontSize", data: Buffer.from("36") },
    { name: "rotation", data: Buffer.from("45") },
    { name: "opacity", data: Buffer.from("0.5") },
  ], "addWatermarkText");
}
