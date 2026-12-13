// NET-05: a host saved for SSH deploys used to be trusted with `StrictHostKeyChecking accept-new`, so the first
// answer from the network (a wrong one included) was written down and trusted. The key is now read and pinned when
// the host is saved, written to a known_hosts file of the app's own, and only that key is accepted.
import { test } from "node:test";
import assert from "node:assert/strict";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, statSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";
import { build } from "esbuild";

const here = dirname(fileURLToPath(import.meta.url));
// Inside agent/ so the bundle resolves agent/node_modules; build/ is ignored by git.
mkdirSync(join(here, "..", "build"), { recursive: true });
const out = mkdtempSync(join(here, "..", "build", "ssh-host-key-test-"));

/** Bundles one source module (its own imports included) and imports it. */
async function bundle(name) {
	const outfile = join(out, `${name}.mjs`);
	await build({
		entryPoints: [join(here, "..", "src", `${name}.ts`)],
		outfile,
		bundle: true,
		platform: "node",
		format: "esm",
		packages: "external",
		logLevel: "error",
	});
	return import(pathToFileURL(outfile).href);
}

const secure = await bundle("secure");
secure.initStoreKey("0".repeat(64));
const { Integrations, sshFingerprint } = await bundle("integrations");

const hostKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIABn0o4m7AzJb8wgXq1z+8+KtuqK5nyX6AX9nOQI2zVG";
const fingerprint = "SHA256:nddc96Fx/Imdm9ZRhn3vOZgpQnZTPDaDdSiSkwcPvGc";

/** A temp HOME for the ssh files, and an agent that reads a scripted host key. */
function rig(scan) {
	const home = mkdtempSync(join(out, "home-"));
	process.env.HOME = home;
	const it = new Integrations(mkdtempSync(join(out, "agent-")), mkdtempSync(join(out, "ws-")), { sshKeyscan: scan });
	return { home, it };
}

test("NET-05: saving a host reads and pins its key, and the config insists on it", async () => {
	let asked;
	const { home, it } = rig(async (host, port) => {
		asked = [host, port];
		return hostKey;
	});
	await it.saveSshHost({ host: "example.test", user: "me", port: 2222 });

	assert.deepEqual(asked, ["example.test", 2222]);
	const [saved] = it.summary().ssh.hosts;
	assert.equal(saved.hostKey, hostKey);
	assert.equal(saved.fingerprint, fingerprint);

	const config = readFileSync(join(home, ".ssh", "config"), "utf8");
	assert.match(config, /StrictHostKeyChecking yes/);
	assert.doesNotMatch(config, /accept-new/);
	assert.match(config, /UserKnownHostsFile "[^"]*\.ssh\/griphub_known_hosts"/);
	assert.match(config, /GlobalKnownHostsFile \/dev\/null/);

	// ssh's own spelling for a port other than 22, and 0600 for both files.
	assert.equal(readFileSync(join(home, ".ssh", "griphub_known_hosts"), "utf8"), `[example.test]:2222 ${hostKey}\n`);
	assert.equal(statSync(join(home, ".ssh", "griphub_known_hosts")).mode & 0o777, 0o600);
	assert.equal(statSync(join(home, ".ssh", "config")).mode & 0o777, 0o600);
});

test("NET-05: a host whose key cannot be read is not saved, with a clear error", async () => {
	const { home, it } = rig(async () => null);
	await assert.rejects(
		it.saveSshHost({ host: "example.test", user: "me" }),
		(error) => /Could not read the SSH host key of example\.test:22/.test(error.message) && /not saved/.test(error.message),
	);
	assert.deepEqual(it.summary().ssh.hosts, []);
	assert.equal(existsSync(join(home, ".ssh", "config")), false);
});

test("NET-05: editing a host keeps its pinned key; another address or port reads one afresh", async () => {
	const seen = [];
	const { it } = rig(async (host, port) => {
		seen.push(`${host}:${port}`);
		return hostKey;
	});
	const first = await it.saveSshHost({ host: "example.test", user: "me" });
	const id = first.ssh.hosts[0].id;
	// Same address and port: a new name or deploy folder must not have to reach the host again.
	await it.saveSshHost({ id, host: "example.test", user: "deploy", port: 22, name: "other", path: "/srv/www" });
	assert.deepEqual(seen, ["example.test:22"]);
	// Another port is another endpoint: the old key is not inherited.
	await it.saveSshHost({ id, host: "example.test", user: "deploy", port: 2222 });
	assert.deepEqual(seen, ["example.test:22", "example.test:2222"]);
});

test("NET-05: a store from before this fix (no hostKey) still gets StrictHostKeyChecking yes, never accept-new", async () => {
	// An entry a version before this fix saved has no hostKey. Writing the config from it must not fall back to
	// accept-new: the key is read on the next use (sshTest/deploy call ensureHostKey), and until then ssh fails
	// loudly instead of trusting the first answer.
	const { home, it } = rig(async () => hostKey);
	it.store.sshHosts = [{ id: "old", name: "example", host: "example.test", port: 22, user: "me" }];
	it.deleteSshHost("nobody"); // rewrites the managed config and known_hosts
	const config = readFileSync(join(home, ".ssh", "config"), "utf8");
	assert.match(config, /Host example\n[\s\S]*StrictHostKeyChecking yes/);
	assert.doesNotMatch(config, /accept-new/);
	assert.equal(readFileSync(join(home, ".ssh", "griphub_known_hosts"), "utf8"), "");
});

test("a fingerprint matches ssh-keygen", () => {
	assert.equal(sshFingerprint(hostKey), fingerprint);
});
