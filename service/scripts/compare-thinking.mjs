#!/usr/bin/env node
/**
 * Compare dictation cleanup with thinking disabled vs enabled on the same transcripts.
 *
 * Usage:
 *   DEEPSEEK_API_KEY=sk-... node scripts/compare-thinking.mjs [samples.json]
 *
 * samples.json format (optional):
 *   [{ "name": "short question", "rawText": "...", "fieldContext": { "before": "..." } }]
 *   or an array of raw transcript strings.
 */
import { readFile } from "node:fs/promises";
import { VoicePolishService } from "../lib/service.js";

const DEFAULT_SAMPLES = [
  {
    name: "短句普通陈述",
    rawText: "嗯，那个，把明天的会议改到下午三点吧。",
  },
  {
    name: "短句带疑问+聊天上下文",
    rawText: "这个报错是不是缓存导致的，我们需要先清一下吗？",
    fieldContext: {
      before: "上次排查结果：数据库连接池没有满，主要是前端请求超时。",
      windowTitle: "Slack - #backend",
    },
  },
  {
    name: "口述改口+并列要求",
    rawText: "帮我整理一下，第一点就是先把接口延迟打点加上，不对，先看日志里的耗时分布；第二点把上下文移到 user 字段里。",
  },
  {
    name: "专有名词+公式+数字",
    rawText: "奈飞的财报显示响应间隔德尔塔 t 等于 t2 减 t1，缩短了百分之二十，一共有三个主要原因。",
  },
];

async function loadSamples(filePath) {
  if (!filePath) return DEFAULT_SAMPLES;
  const raw = JSON.parse(await readFile(filePath, "utf8"));
  if (!Array.isArray(raw)) throw new Error("samples file must be a JSON array");
  return raw.map((item, i) =>
    typeof item === "string"
      ? { name: `sample-${i + 1}`, rawText: item }
      : { name: item.name ?? `sample-${i + 1}`, rawText: String(item.rawText ?? item.raw ?? ""), fieldContext: item.fieldContext, appHint: item.appHint }
  );
}

async function runMode(service, sample, route, thinkingMode) {
  const started = Date.now();
  const result = await service.polish({
    rawText: sample.rawText,
    fieldContext: sample.fieldContext,
    appHint: sample.appHint,
    llm: { ...route, thinkingMode, thinkingControl: "thinking" },
  });
  return {
    ms: Date.now() - started,
    text: result.text,
    fallback: result.fallback,
    reason: result.reason,
    usage: result.usage,
  };
}

const apiKey = process.env.DEEPSEEK_API_KEY || process.env.OPENAI_API_KEY;
if (!apiKey) {
  console.error("Missing DEEPSEEK_API_KEY (or OPENAI_API_KEY). Example:\n  DEEPSEEK_API_KEY=sk-... node scripts/compare-thinking.mjs");
  process.exit(1);
}

const route = {
  baseURL: process.env.LLM_BASE_URL || "https://api.deepseek.com",
  model: process.env.LLM_MODEL || "deepseek-flash",
  apiKey,
};

const samples = await loadSamples(process.argv[2]);
const service = new VoicePolishService({ config: { deepSeekIntentReview: false } });

console.log(`Model: ${route.model} @ ${route.baseURL} (${samples.length} samples)\n`);

for (const sample of samples) {
  const [off, on] = await Promise.all([
    runMode(service, sample, route, "disabled"),
    runMode(service, sample, route, "enabled"),
  ]);
  const same = off.text === on.text;
  console.log(`=== ${sample.name} ===`);
  console.log(`原文: ${sample.rawText}`);
  console.log(`[关思考] ${off.ms}ms${off.fallback ? ` (fallback:${off.reason})` : ""}: ${off.text}`);
  console.log(`[开思考] ${on.ms}ms${on.fallback ? ` (fallback:${on.reason})` : ""}: ${on.text}`);
  console.log(`一致: ${same ? "是" : "否"}\n`);
}
