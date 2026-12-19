// NET-04: plain http is only allowed to this machine. MCP already had this rule; ntfy, the custom DoH endpoint and
// skill downloads now share it.
import { test } from "node:test";
import assert from "node:assert/strict";
import { bundle, tempDir } from "./helpers.mjs";

const { Skills } = await bundle("skills");
const { validateCustomDohUrl } = await bundle("dns");
const { checkMcpUrl } = await bundle("mcp");
const { checkConfig } = await bundle("notify");

test("a skill cannot be fetched over public http", async (t) => {
	const dir = tempDir(t);
	const skills = new Skills(dir, dir, () => undefined);
	await assert.rejects(skills.install("http://example.com/SKILL.md", () => {}), /https/);
	await assert.rejects(skills.install("http://93.184.216.34/SKILL.md", () => {}), /https/);
	// A hostname that only starts with "127." is public DNS, not loopback.
	await assert.rejects(skills.install("http://127.evil.com/SKILL.md", () => {}), /https/);
});

test("a custom DoH endpoint must be https, or http on this phone", () => {
	assert.match(validateCustomDohUrl("http://dns.example/dns-query"), /https/);
	assert.match(validateCustomDohUrl("http://10.0.0.5/dns-query"), /https/);
	assert.match(validateCustomDohUrl("http://127.evil.com/dns-query"), /https/);
	assert.equal(validateCustomDohUrl("http://127.0.0.1:8053/dns-query"), null);
	assert.equal(validateCustomDohUrl("http://[::1]:8053/dns-query"), null);
	assert.equal(validateCustomDohUrl("http://[::ffff:127.0.0.1]:8053/dns-query"), null, "hex-mapped IPv4 loopback");
	assert.equal(validateCustomDohUrl("https://dns.example/dns-query"), null);
	assert.equal(validateCustomDohUrl(""), null);
});

test("MCP and ntfy plain-http loopback checks are not fooled by a 127. prefix hostname", () => {
	assert.equal(checkMcpUrl("https://mcp.example/mcp"), "https://mcp.example/mcp");
	assert.doesNotThrow(() => checkMcpUrl("http://127.0.0.1:3000/mcp"));
	assert.doesNotThrow(() => checkMcpUrl("http://[::1]:3000/mcp"));
	assert.throws(() => checkMcpUrl("http://127.evil.com/mcp"), /Plain http/);
	assert.equal(checkConfig({ url: "https://ntfy.example/topic1234", topic: "topic-test" }), null);
	assert.equal(checkConfig({ url: "http://127.0.0.1:8080/topic1234", topic: "topic-test" }), null);
	assert.match(checkConfig({ url: "http://127.evil.com/topic1234", topic: "topic-test" }) ?? "", /https/);
});
