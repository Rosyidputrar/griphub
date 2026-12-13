// web_search used to end every chain with DuckDuckGo/Brave scraping, so a query left for a third party the user never
// configured even when a search key was set (NET-14). The keyless scrapers now run only when no backend is configured.
import { test } from "node:test";
import assert from "node:assert/strict";
import { bundle } from "./helpers.mjs";

const { webSearch, readCapped } = await bundle("web");

/** Every keyed / router backend off unless a test turns one on. */
const keys = (over = {}) => ({
	brave: [],
	tavily: [],
	s1: [],
	tinyfish: [],
	s1Search: false,
	s1Crawl: false,
	s1Screenshot: false,
	tinyfishSearch: false,
	openaiSearch: false,
	anthropicSearch: false,
	braveSearch: false,
	tavilySearch: false,
	...over,
});

/** Replaces the global fetch for one test, restoring it afterwards. */
async function withFetch(fn, run) {
	const original = globalThis.fetch;
	const calls = [];
	globalThis.fetch = async (url, init) => {
		calls.push(String(url));
		return fn(String(url), init);
	};
	try {
		return { calls, result: await run() };
	} finally {
		globalThis.fetch = original;
	}
}

test("a configured key stops the chain: no DuckDuckGo/Brave scraping behind the user's back", async () => {
	const { calls } = await withFetch(
		async () => new Response("no", { status: 500 }),
		() => assert.rejects(webSearch("harga emas", 5, keys({ brave: ["k"], braveSearch: true })), /configured/),
	);
	assert.equal(calls.length, 1, "only the chosen provider was asked");
	assert.match(calls[0], /^https:\/\/api\.search\.brave\.com\//);
	assert.ok(!calls.some((u) => /duckduckgo|:\/\/search\.brave\.com/.test(u)), `scraper reached: ${calls.join(", ")}`);
});

test("with nothing configured the built-in scraper still answers (the documented keyless default)", async () => {
	const { calls } = await withFetch(
		async () => new Response("anomaly-modal", { status: 202 }),
		() => assert.rejects(webSearch("harga emas", 5, keys()), /DuckDuckGo/),
	);
	assert.ok(calls.some((u) => u.includes("duckduckgo")), `expected the built-in scraper: ${calls.join(", ")}`);
});

test("readCapped reads at most its budget and cancels the rest (NET-11)", async () => {
	const text = await readCapped(new Response(new Uint8Array(200_000)), 1000);
	assert.equal(text.length, 1000);
	assert.equal(await readCapped(new Response("small"), 1000), "small");
});
