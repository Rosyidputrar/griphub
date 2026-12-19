// web_fetch fetched any address the model or a page named, and followed redirects inside fetch: a page that said
// "go to http://169.254.169.254/..." (a cloud server's metadata service) or 127.0.0.1:<port> (a database, an admin page,
// the preview server) had the answer read back to the agent (BE-03). Every address is now looked at before it is fetched,
// on every hop.
import { test } from "node:test";
import assert from "node:assert/strict";
import { createServer } from "node:http";
import { Agent, fetch as undiciFetch } from "undici";
import { bundle } from "./helpers.mjs";

const { isPrivateAddress, assertPublicUrl, fetchPublic, webFetch, pinnedLookup, assertNoSecretInUrl, webTools } = await bundle("web");

test("which addresses are private", () => {
	for (const ip of [
		"127.0.0.1", "127.255.255.254", "0.0.0.0", "10.0.0.1", "10.255.255.255", "172.16.0.1", "172.31.255.255", "192.168.1.1", "169.254.169.254",
		"100.64.0.1", "100.127.255.255", "192.0.0.1", "198.18.0.1", "224.0.0.1", "255.255.255.255", "240.0.0.1",
		"::1", "::", "fe80::1", "fc00::1", "fd12:3456::1", "ff02::1", "::ffff:127.0.0.1", "::ffff:169.254.169.254", "::ffff:7f00:1", "64:ff9b::a00:1", "[::1]", "fe80::1%eth0",
	]) {
		assert.equal(isPrivateAddress(ip), true, ip);
	}
	for (const ip of ["8.8.8.8", "1.1.1.1", "172.15.255.255", "172.32.0.1", "100.63.255.255", "100.128.0.1", "169.253.0.1", "192.169.0.1", "198.20.0.1", "223.255.255.255", "2606:4700:4700::1111", "2a00:1450:4001::200e", "::ffff:8.8.8.8", "not an address"]) {
		assert.equal(isPrivateAddress(ip), false, ip);
	}
});

const resolver = (table) => async (host) => {
	if (!(host in table)) throw new Error(`ENOTFOUND ${host}`);
	return table[host];
};

test("addresses written out, names for this machine, and names that resolve to private addresses are refused", async () => {
	const resolve = resolver({ "public.example": ["93.184.216.34"], "internal.example": ["10.0.0.5"], "mixed.example": ["93.184.216.34", "127.0.0.1"], "v6.example": ["::1"] });
	for (const u of ["http://127.0.0.1:8080/", "http://169.254.169.254/latest/meta-data/", "http://[::1]/", "http://[::ffff:127.0.0.1]/", "http://2130706433/", "http://0x7f.1/", "http://localhost/", "http://app.localhost/", "http://internal.example/", "http://mixed.example/", "http://v6.example/", "http://0177.0.0.1/"]) {
		await assert.rejects(assertPublicUrl(new URL(u), resolve), /private or local/, u);
	}
	await assertPublicUrl(new URL("https://public.example/page"), resolve);
	await assertPublicUrl(new URL("http://93.184.216.34/"), resolve);
	await assert.rejects(assertPublicUrl(new URL("file:///etc/passwd"), resolve), /only fetches http and https/);
	await assert.rejects(assertPublicUrl(new URL("ftp://public.example/x"), resolve), /only fetches http and https/);
});

/** A fetch that answers from a table of [status, location|body], and remembers what it was asked. */
function fake(table) {
	const asked = [];
	const fetchFn = async (url, init) => {
		asked.push([url, init.redirect]);
		const [status, value] = table[url] ?? [404, "not found"];
		if (status >= 300 && status < 400) return new Response(null, { status, headers: { location: value } });
		return new Response(value, { status, headers: { "content-type": "text/plain" } });
	};
	return { fetchFn, asked };
}
const publicOnly = resolver({ "a.example": ["93.184.216.34"], "b.example": ["93.184.216.35"], "evil.example": ["93.184.216.36"], "rebind.example": ["10.1.2.3"] });

test("a redirect to a private address is not followed (the first hop is public)", async () => {
	for (const target of ["http://169.254.169.254/latest/meta-data/", "http://127.0.0.1:9200/", "http://[::1]/", "http://localhost:3000/", "http://rebind.example/", "file:///etc/passwd"]) {
		const { fetchFn, asked } = fake({ "https://evil.example/go": [302, target] });
		await assert.rejects(webFetch("https://evil.example/go", undefined, { fetch: fetchFn, resolve: publicOnly }), /private or local|only fetches http/, target);
		assert.equal(asked.length, 1, `${target}: the private address was never requested`);
		assert.equal(asked[0][1], "manual", "redirects are handled here, not inside fetch");
	}
});

test("redirects between public addresses are followed, relative ones too, and the page's address is the last hop", async () => {
	const { fetchFn, asked } = fake({
		"https://a.example/start": [301, "https://b.example/one"],
		"https://b.example/one": [302, "/two?x=1"],
		"https://b.example/two?x=1": [200, "hello"],
	});
	const page = await webFetch("a.example/start", undefined, { fetch: fetchFn, resolve: publicOnly });
	assert.equal(page.text, "hello");
	assert.equal(page.url, "https://b.example/two?x=1");
	assert.equal(asked.length, 3);
});

test("a loop of redirects ends", async () => {
	const { fetchFn, asked } = fake({ "https://a.example/x": [302, "https://a.example/x"] });
	await assert.rejects(webFetch("https://a.example/x", undefined, { fetch: fetchFn, resolve: publicOnly }), /stopped after 10 redirects/);
	assert.equal(asked.length, 11);
});

test("plain http to a public host is refused instead of being read (NET-13)", async () => {
	const { fetchFn, asked } = fake({ "http://a.example/page": [200, "readable on the way"] });
	for (const u of ["http://a.example/page", "http://93.184.216.34/"]) {
		await assert.rejects(webFetch(u, undefined, { fetch: fetchFn, resolve: publicOnly }), /https/, u);
	}
	assert.equal(asked.length, 0, "nothing was sent over plain http");
});

test("a redirect from https to a public http page is refused too", async () => {
	const { fetchFn, asked } = fake({
		"https://a.example/go": [302, "http://b.example/plain"],
		"http://b.example/plain": [200, "readable on the way"],
	});
	await assert.rejects(webFetch("https://a.example/go", undefined, { fetch: fetchFn, resolve: publicOnly }), /https/);
	assert.equal(asked.length, 1, "only the https hop was requested");
});

test("an address of this machine is refused before anything is sent (a real server that would have answered)", async () => {
	let hits = 0;
	const server = createServer((_, res) => {
		hits++;
		res.end("INTERNAL-ONLY: credentials");
	});
	await new Promise((r) => server.listen(0, "127.0.0.1", r));
	try {
		const port = server.address().port;
		for (const u of [`http://127.0.0.1:${port}/`, `http://localhost:${port}/`, `127.0.0.1:${port}`]) {
			await assert.rejects(webFetch(u), /private or local/, u);
		}
		assert.equal(hits, 0, "the server was never reached");
	} finally {
		await new Promise((done) => server.close(done));
	}
});

test("a name that answers public, then private, is resolved once and the connection is pinned to the public address", async () => {
	let calls = 0;
	// The first lookup is the check; the second would be the attack. It must never happen.
	const rebinding = async () => (++calls === 1 ? ["93.184.216.34"] : ["10.0.0.5"]);
	const { fetchFn } = fake({ "https://rebind.example/": [200, "public page"] });
	const pinned = [];
	const page = await webFetch("https://rebind.example/", undefined, {
		fetch: fetchFn,
		resolve: rebinding,
		dispatcher: (addresses) => {
			pinned.push(addresses);
			return { close: async () => {} };
		},
	});
	assert.equal(page.text, "public page");
	assert.equal(calls, 1, "the name was resolved exactly once");
	assert.deepEqual(pinned, [["93.184.216.34"]], "the dispatcher was given the checked address");

	// What the pinned connection asks for: the checked IP, not a fresh lookup of the name.
	const lookup = pinnedLookup(pinned[0]);
	const seen = await new Promise((ok, fail) => lookup("rebind.example", { all: true }, (e, a) => (e ? fail(e) : ok(a))));
	assert.deepEqual(seen, [{ address: "93.184.216.34", family: 4 }]);
});

test("the pinned dispatcher connects to the checked IP and keeps the hostname for the Host header", async () => {
	const server = createServer((req, res) => res.end(`HOST=${req.headers.host}`));
	await new Promise((r) => server.listen(0, "127.0.0.1", r));
	const port = server.address().port;
	const agent = new Agent({ connect: { lookup: pinnedLookup(["127.0.0.1"]) } });
	try {
		// A name that does not resolve at all: only the pinned address can make this connect.
		const res = await undiciFetch(`http://rebind.example:${port}/`, { dispatcher: agent });
		assert.equal(await res.text(), `HOST=rebind.example:${port}`);
	} finally {
		await agent.close();
		await new Promise((done) => server.close(done));
	}
});

test("every redirect hop is pinned to the addresses checked for that hop", async () => {
	const { fetchFn } = fake({
		"https://a.example/start": [301, "https://b.example/one"],
		"https://b.example/one": [200, "done"],
	});
	const pinned = [];
	await webFetch("https://a.example/start", undefined, {
		fetch: fetchFn,
		resolve: publicOnly,
		dispatcher: (addresses) => {
			pinned.push(addresses);
			return { close: async () => {} };
		},
	});
	assert.deepEqual(pinned, [["93.184.216.34"], ["93.184.216.35"]]);
});

test("URLs that visibly carry a credential are refused before they are fetched", async () => {
	const secrets = [
		"https://public.example/page?token=0123456789abcdef0123456789abcdef",
		"https://public.example/page?api_key=sk-live-abcdefghijklmnopqrstuvwx",
		"https://public.example/page?password=correct-horse-battery-staple",
		"https://public.example/callback?access_token=eyJhbGciOiJIUzI1NiJ9.abcdefghijklmnop",
		"https://public.example/reset/0123456789abcdef0123456789abcdef/",
		"https://public.example/x?q=QUJDREVGR0hJSktMTU5PqRSTVV2WXl0MTIzNDU2",
	];
	for (const u of secrets) {
		const { fetchFn, asked } = fake({});
		await assert.rejects(webFetch(u, undefined, { fetch: fetchFn, resolve: publicOnly }), /credential/, u);
		assert.equal(asked.length, 0, `${u}: nothing was sent`);
	}
	for (const u of [
		"https://public.example/page?key=value",
		"https://public.example/doc?token=short",
		"https://public.example/getting-started-with-the-api",
		"https://public.example/page?id=12345",
		"https://public.example/release-2026-12-13",
		"https://github.com/org/repo/commit/0123456789abcdef0123456789abcdef01234567",
	]) {
		assert.doesNotThrow(() => assertNoSecretInUrl(new URL(u)), u);
	}
});

test("web_fetch and web_screenshot refuse internal URLs before the crawler or renderer sees them", async () => {
	const keys = { s1: ["test-key"], s1Crawl: true, s1Screenshot: true, s1Search: false, tinyfish: [], tinyfishSearch: false, brave: [], tavily: [], openaiSearch: false, anthropicSearch: false };
	const tools = webTools(() => keys, () => "/tmp");
	const byName = (name) => tools.find((t) => t.name === name);
	await assert.rejects(byName("web_fetch").execute("id", { url: "https://127.0.0.1:9200/" }), /private or local/);
	await assert.rejects(byName("web_fetch").execute("id", { url: "https://169.254.169.254/latest/meta-data/" }), /private or local/);
	await assert.rejects(byName("web_screenshot").execute("id", { url: "https://[::1]:3000/" }), /private or local/);
	await assert.rejects(byName("web_fetch").execute("id", { url: "http://127.0.0.1:9200/" }), /https/);
	await assert.rejects(byName("web_screenshot").execute("id", { url: "http://[::1]:3000/" }), /https/);
	await assert.rejects(
		byName("web_fetch").execute("id", { url: "https://public.example/page?token=0123456789abcdef0123456789abcdef" }),
		/credential/,
	);
});

test("web_fetch refuses plain http to a public host before Search1API's crawler sees it (NET-13)", async () => {
	const keys = { s1: ["test-key"], s1Crawl: true, s1Screenshot: false, s1Search: false, tinyfish: [], tinyfishSearch: false, brave: [], tavily: [], openaiSearch: false, anthropicSearch: false };
	const tools = webTools(() => keys, () => "/tmp");
	const fetchTool = tools.find((t) => t.name === "web_fetch");
	await assert.rejects(fetchTool.execute("id", { url: "http://93.184.216.34/page" }), /https/);
});

test("a redirect hop that carries a credential in its URL is refused (DLP on every hop)", async () => {
	const { fetchFn } = fake({
		"https://a.example/start": [301, "https://b.example/page?token=0123456789abcdef0123456789abcdef"],
	});
	await assert.rejects(
		webFetch("https://a.example/start", undefined, { fetch: fetchFn, resolve: publicOnly }),
		/credential/,
	);
});

test("fetchPublic cancels an unread body and bounds the wait for a stuck connection", async () => {
	let canceled = 0;
	let destroyed = 0;
	const fetch = async () =>
		new Response(
			new ReadableStream({
				pull(c) {
					c.enqueue(new Uint8Array(1024));
				},
				cancel() {
					canceled++;
				},
			}),
			{ status: 200 },
		);
	const dispatcher = () => ({ close: () => new Promise(() => {}), destroy: async () => void destroyed++ });
	const started = Date.now();
	await assert.rejects(
		fetchPublic("https://a.example/x", { deps: { fetch, resolve: publicOnly, dispatcher }, onResponse: async () => { throw new Error("boom"); } }),
		/boom/,
	);
	assert.equal(canceled, 1, "the unread body was cancelled");
	assert.equal(destroyed, 1, "the stuck agent was destroyed");
	assert.ok(Date.now() - started < 5000, "the close did not hang");
});

test("a redirect loop cancels every response body", async () => {
	let canceled = 0;
	let fetches = 0;
	const fetch = async () => {
		fetches++;
		return new Response(
			new ReadableStream({
				pull(c) {
					c.enqueue(new Uint8Array(1));
				},
				cancel() {
					canceled++;
				},
			}),
			{ status: 302, headers: { location: "https://a.example/x" } },
		);
	};
	const dispatcher = () => ({ close: async () => {}, destroy: async () => {} });
	await assert.rejects(fetchPublic("https://a.example/x", { deps: { fetch, resolve: publicOnly, dispatcher } }), /stopped after 10 redirects/);
	assert.equal(fetches, 11);
	assert.equal(canceled, 11);
});
