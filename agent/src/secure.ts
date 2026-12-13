/**
 * At-rest encryption for the app's own secrets (GitHub/Vercel tokens, search
 * keys, MCP env/headers). The key is created and wrapped by the Android
 * Keystore on the Kotlin side; on the phone it reaches the host as the first
 * record on stdin (`{"type":"store_key",...}`, see host.ts), never through the
 * process environment: a shell the agent runs has the same UID and can read
 * `/proc/<pid>/environ` (SEC-01). A server daemon has no handshake from an app,
 * so it keeps its key in `~/.griphub/env` (mode 600) and host.ts calls
 * `initStoreKeyFromEnv` for it; the phone path never reads that variable.
 *
 * Files written before encryption was enabled are read as plain JSON and
 * encrypted on the next save.
 *
 * A store is written whole or not at all, with the last good copy kept beside
 * it, and one that cannot be read is set aside and reported instead of being
 * taken for an empty one (state.ts).
 */

import { createCipheriv, createDecipheriv, randomBytes } from "node:crypto";
import { readFileSync } from "node:fs";
import { StoreLocked, atomicWrite, keepBackup, loadStore } from "./state.js";

const PREFIX = "enc1:";

interface StoreKeySlot {
	key: Buffer | null;
}

// One key per process, shared even when test helpers bundle secure.ts more
// than once (each bundle would otherwise hold its own copy).
const KEY_SLOT = Symbol.for("griphub.storeKey");
const slot = (): StoreKeySlot => {
	const g = globalThis as unknown as Record<symbol, StoreKeySlot>;
	return (g[KEY_SLOT] ??= { key: null });
};

/**
 * Takes the master key from the app's handshake. Ignored unless it is exactly
 * 64 hex characters; a key already set is kept (the first handshake wins).
 * Never throws with the value in the message: callers log only that it failed.
 */
export function initStoreKey(hex: unknown): boolean {
	if (typeof hex !== "string" || !/^[0-9a-f]{64}$/i.test(hex)) return false;
	if (!slot().key) slot().key = Buffer.from(hex, "hex");
	return true;
}

/** Whether a handshake (or the server's env file) has supplied a key yet. */
export function hasStoreKey(): boolean {
	return slot().key !== null;
}

/**
 * Server mode only: a daemon's key comes from `~/.griphub/env` (systemd
 * EnvironmentFile), as it has no app to send a handshake. It is removed from
 * the environment once read, so the shells the server agent runs do not
 * inherit it. Phone hosts must not call this: their key arrives on stdin.
 */
export function initStoreKeyFromEnv(): boolean {
	const hex = process.env.GRIPHUB_STORE_KEY;
	delete process.env.GRIPHUB_STORE_KEY;
	return hex ? initStoreKey(hex) : false;
}

function key(): Buffer | null {
	return slot().key;
}

/** The JSON in [file], decrypted when it is encrypted. Throws when it cannot be read (StoreLocked when only the key is missing). */
function decode(file: string): unknown {
	const raw = readFileSync(file, "utf8");
	if (!raw.startsWith(PREFIX)) return JSON.parse(raw);
	const k = key();
	if (!k) throw new StoreLocked();
	const buf = Buffer.from(raw.slice(PREFIX.length), "base64");
	const decipher = createDecipheriv("aes-256-gcm", k, buf.subarray(0, 12));
	decipher.setAuthTag(buf.subarray(12, 28));
	return JSON.parse(Buffer.concat([decipher.update(buf.subarray(28)), decipher.final()]).toString("utf8"));
}

/** Every store holds an object or a list; `null` is what an unreadable one used to turn into. */
const present = (v: unknown) => v !== null && v !== undefined;

/**
 * The store in [file], or [fallback] when there is none. A store that is there but unreadable (cut short, saved with
 * another key) or of the wrong shape ([valid]) is not an empty one: it is moved aside, the last good copy is used if
 * there is one, and the host tells the person (see loadStore).
 */
export function readSecureJson<T>(file: string, fallback: T, valid: (v: unknown) => boolean = present): T {
	return loadStore(file, decode, fallback, (v) => present(v) && valid(v));
}

/** The JSON in [file] as it is, for a caller that must know whether it could be read: throws when it cannot. */
export function readSecureJsonStrict(file: string): unknown {
	return decode(file);
}

export function writeSecureJson(file: string, value: unknown) {
	if (value === null || value === undefined) throw new Error("Refusing to write an empty store.");
	const json = JSON.stringify(value, null, 2);
	const k = key();
	if (!k) {
		// Fail closed: writing secrets in plaintext because the Keystore key
		// is missing used to silently downgrade every stored token.
		throw new Error("No store key available: refusing to write secrets in plaintext. Restart the app (or reset saved keys) and try again.");
	}
	const iv = randomBytes(12);
	const cipher = createCipheriv("aes-256-gcm", k, iv);
	const ct = Buffer.concat([cipher.update(json, "utf8"), cipher.final()]);
	keepBackup(file, decode, present);
	atomicWrite(file, PREFIX + Buffer.concat([iv, cipher.getAuthTag(), ct]).toString("base64"));
}
