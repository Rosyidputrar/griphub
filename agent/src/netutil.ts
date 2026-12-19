/**
 * Small network-address helpers shared by the agent modules.
 */

import { isIP } from "node:net";

/**
 * Whether [host] is this machine's loopback. A string prefix is not enough: `127.evil.com` is a public DNS name that
 * merely starts with "127.". An IPv4 loopback is an address whose first octet is 127 (127.0.0.0/8); IPv6 loopback is
 * `::1` (and the IPv4-mapped `::ffff:127.x.x.x` form).
 */
export function isLoopbackHost(host: string): boolean {
	const h = host.replace(/^\[|\]$/g, "").toLowerCase();
	if (h === "localhost" || h.endsWith(".localhost") || h === "::1") return true;
	if (isIP(h) === 4) return h.startsWith("127.");
	if (isIP(h) === 6) return /^::ffff:127\.\d+\.\d+\.\d+$/.test(h) || /^::ffff:7f[0-9a-f]{2}:[0-9a-f]{1,4}$/.test(h);
	return false;
}
