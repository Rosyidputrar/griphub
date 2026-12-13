// generate_image may receive a link instead of the picture's base64. That link was fetched without any address check
// and without a size cap: it could probe an internal HTTPS service or exhaust the host's memory (NET-10). It now goes
// through assertPublicUrl, a byte cap, and a magic-bytes check.
import { test } from "node:test";
import assert from "node:assert/strict";
import { bundle } from "./helpers.mjs";

const { generateImage } = await bundle("providers");

const PNG = Buffer.from(
	"iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=",
	"base64",
);

/** Answers the image request with [link], then serves the link from [picture]. */
function stub(link, picture) {
	const calls = [];
	const original = globalThis.fetch;
	globalThis.fetch = async (url) => {
		calls.push(String(url));
		if (String(url).endsWith("/images/generations")) {
			return new Response(JSON.stringify({ data: [{ url: link }] }), { status: 200, headers: { "content-type": "application/json" } });
		}
		return picture();
	};
	return { calls, restore: () => (globalThis.fetch = original) };
}

test("a private link in the answer is refused before it is fetched", async () => {
	const s = stub("https://127.0.0.1:8443/internal.png", () => new Response("secret"));
	try {
		await assert.rejects(generateImage("https://router.test/v1", "sk-test", "m", "a cat", "1024x1024"), /private or local/);
		assert.equal(s.calls.length, 1, "the private address was never requested");
	} finally {
		s.restore();
	}
});

test("the link must return real picture bytes, not an error page", async () => {
	const s = stub("https://93.184.216.34/pic.png", () => new Response("<html>nope</html>", { status: 200 }));
	try {
		await assert.rejects(generateImage("https://router.test/v1", "sk-test", "m", "a cat", "1024x1024"), /PNG, JPEG, GIF or WebP/);
	} finally {
		s.restore();
	}
});

test("an oversized link is capped instead of read whole", async () => {
	const s = stub("https://93.184.216.34/big.png", () => new Response(new Uint8Array(21 * 1024 * 1024)));
	try {
		await assert.rejects(generateImage("https://router.test/v1", "sk-test", "m", "a cat", "1024x1024"), /larger than 20 MB/);
	} finally {
		s.restore();
	}
});

test("a real PNG link is accepted and returned as base64", async () => {
	const s = stub("https://93.184.216.34/pic.png", () => new Response(PNG, { status: 200, headers: { "content-type": "image/png" } }));
	try {
		const b64 = await generateImage("https://router.test/v1", "sk-test", "m", "a cat", "1024x1024");
		assert.equal(Buffer.from(b64, "base64").subarray(0, 8).toString("hex"), "89504e470d0a1a0a");
	} finally {
		s.restore();
	}
});
