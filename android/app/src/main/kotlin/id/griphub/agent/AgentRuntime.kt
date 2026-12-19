package id.griphub.agent

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.system.Os
import android.util.Log
import java.io.File
import java.io.InputStream
import java.io.OutputStream
import java.security.KeyStore
import java.security.cert.X509Certificate
import java.util.Base64
import java.util.concurrent.Executors
import java.util.zip.ZipInputStream

/**
 * Owns the Node.js child process that runs the pi agent host.
 *
 * Binaries ship as lib*.so in the APK's native library dir (the only place an
 * app targeting API 29+ may exec from). The agent's JavaScript ships in
 * assets/agent.zip and is unpacked to filesDir whenever agent.stamp changes.
 */
object AgentRuntime {
    private const val TAG = "AgentRuntime"
    private val KEY_PATTERN = Regex("^[0-9a-fA-F]{64}$")

    interface Listener {
        fun onStdout(line: String)
        fun onStderr(line: String)
        fun onExit(code: Int)
    }

    var listener: Listener? = null

    private val main = Handler(Looper.getMainLooper())
    private val io = Executors.newCachedThreadPool()

    /**
     * One writer, in the order [send] was called: a cached pool per line let a later line's task take the stdin lock
     * first, which reordered JSONL records (BUG-04). A single thread is a FIFO queue and still never blocks the UI.
     */
    private val writer = Executors.newSingleThreadExecutor()
    private var process: Process? = null
    private var stdin: OutputStream? = null

    val isRunning: Boolean get() = process?.isAlive == true

    fun paths(context: Context): Map<String, String> {
        val files = context.filesDir
        val home = File(files, "home")
        return mapOf(
            "home" to home.path,
            "agentDir" to File(home, ".pi/agent").path,
            "workspace" to File(home, "workspace").path,
            "hostDir" to File(files, "agent").path,
            "nativeLibDir" to context.applicationInfo.nativeLibraryDir,
        )
    }

    /**
     * The V8 old-space cap for this phone. A low-RAM device gets half of its small heap (a 1 GB cap on a 2 GB phone is
     * most of what the OS will give us, so the host dies with the whole app); a bigger phone keeps the old 1 GB at
     * most, scaled by what Android says the app may use.
     */
    private fun nodeHeapMb(context: Context): Int {
        val am = context.getSystemService(Context.ACTIVITY_SERVICE) as? android.app.ActivityManager
        val memoryClass = am?.memoryClass ?: 512 // MiB the VM may use; a rough proxy for what the phone can spare
        return if (am?.isLowRamDevice == true) {
            (memoryClass / 2).coerceIn(128, 512)
        } else {
            (memoryClass * 2).coerceIn(512, 1024)
        }
    }

    /**
     * Prepares the on-device toolchain (bundle, symlinks, CA file) and returns
     * the environment every process the app launches should run with: the
     * agent host, and later shells and terminals.
     */
    @Synchronized
    fun prepareEnvironment(context: Context): Map<String, String> {
        val p = paths(context)
        val nativeDir = File(p.getValue("nativeLibDir"))
        val agentDir = File(p.getValue("agentDir"))
        val workspace = File(p.getValue("workspace"))
        val home = File(p.getValue("home"))
        val tmp = File(context.cacheDir, "tmp")
        val bin = File(agentDir, "bin")
        val gitExec = File(agentDir, "libexec/git-core")
        val gitTemplates = File(agentDir, "share/git-core/templates")

        extractAssets(context, File(p.getValue("hostDir")))
        listOf(agentDir, workspace, tmp, gitTemplates, File(home, ".ssh")).forEach { it.mkdirs() }
        linkBinaries(nativeDir, bin, gitExec)
        val caFile = File(context.filesDir, "cacerts.pem")
        exportTrustedCerts(context, caFile)

        val env = linkedMapOf(
            "HOME" to home.path,
            "PI_CODING_AGENT_DIR" to agentDir.path,
            "GRIPHUB_WORKSPACE" to workspace.path,
            "TMPDIR" to tmp.path,
            "PATH" to "${bin.path}:/system/bin:/system/xbin",
            "LD_LIBRARY_PATH" to nativeDir.path,
            "SHELL" to "/system/bin/sh",
            "TERM" to "dumb",
            "LANG" to "en_US.UTF-8",
            "PI_SKIP_VERSION_CHECK" to "1",
            // GripHub AI Agent sends no telemetry; keep pi's install ping off even if a future version bundles it.
            "PI_TELEMETRY" to "0",
            "NODE_OPTIONS" to "--max-old-space-size=${nodeHeapMb(context)}",
            // The Termux builds look under /data/data/com.termux; point them at ours.
            "GIT_EXEC_PATH" to gitExec.path,
            "GIT_TEMPLATE_DIR" to gitTemplates.path,
            "GIT_CONFIG_NOSYSTEM" to "1",
            "GIT_PAGER" to "cat",
            "PAGER" to "cat",
            "GIT_SSH_COMMAND" to "ssh -o UserKnownHostsFile=${home.path}/.ssh/known_hosts",
            // Linux container (see tool/box.sh); the rootfs is installed on demand.
            "GRIPHUB_HOME" to home.path,
            "GRIPHUB_FILES" to context.filesDir.path,
            "GRIPHUB_ROOTFS" to File(context.filesDir, "linux/rootfs").path,
            "GRIPHUB_PROOT" to File(nativeDir, "libproot.so").path,
            "GRIPHUB_PROOT_LOADER" to File(nativeDir, "libproot_loader.so").path,
        )
        if (caFile.length() > 0) {
            env["NODE_EXTRA_CA_CERTS"] = caFile.path
            env["SSL_CERT_FILE"] = caFile.path
            env["GIT_SSL_CAINFO"] = caFile.path
            env["CURL_CA_BUNDLE"] = caFile.path
        }
        return env
    }

    @Synchronized
    fun start(context: Context, storeKey: String, extraEnv: Map<String, String> = emptyMap()) {
        if (isRunning) return
        // The master key is never put in the environment (SEC-01): the agent's own shells have the same UID and could
        // read it from /proc/<pid>/environ. It goes over stdin as the first protocol record instead.
        require(KEY_PATTERN.matches(storeKey)) { "the store key is not 64 hex characters" }
        val p = paths(context)
        val env = prepareEnvironment(context)
        val pb = ProcessBuilder(
            File(p.getValue("nativeLibDir"), "libnode.so").path,
            File(p.getValue("hostDir"), "host.mjs").path,
        ).directory(File(p.getValue("workspace")))
        pb.environment().apply {
            putAll(env)
            putAll(extraEnv)
            // An older app passed it this way; never let it through even if a caller still does.
            remove("GRIPHUB_STORE_KEY")
        }
        launch(pb, storeKey)
    }

    /**
     * Runs [argv] in place of the host: for a server agent, `ssh ... griphub-attach`, whose stdin and stdout carry the
     * same JSONL as the phone's own host (server_agent.md). The store key stays on the phone: the server has its own.
     */
    @Synchronized
    fun startRemote(context: Context, argv: List<String>, extraEnv: Map<String, String> = emptyMap()) {
        if (isRunning) return
        require(argv.isNotEmpty()) { "no command to run" }
        // Preparing the environment is also what links ssh and rsync into bin/, so it comes before looking for them.
        val env = prepareEnvironment(context)
        require(File(argv[0]).canExecute()) { "${argv[0]} cannot be run" }
        val pb = ProcessBuilder(argv).directory(File(paths(context).getValue("home")))
        pb.environment().apply {
            putAll(env)
            putAll(extraEnv)
            remove("GRIPHUB_STORE_KEY")
        }
        launch(pb)
    }

    /** Starts the process and wires its output, errors and exit to the listener. */
    private fun launch(pb: ProcessBuilder, storeKey: String? = null) {
        val proc = pb.start()
        // The host reads this before `ready`, before any store: it is the first record on stdin.
        if (storeKey != null) {
            try {
                proc.outputStream.write("{\"type\":\"store_key\",\"key\":\"$storeKey\"}\n".toByteArray())
                proc.outputStream.flush()
            } catch (e: Exception) {
                proc.destroyForcibly()
                // No key in the message: only that the host did not take it.
                throw IllegalStateException("the agent host did not take the store key", e)
            }
        }
        process = proc
        stdin = proc.outputStream
        io.execute { pumpLines(proc.inputStream) { line -> main.post { listener?.onStdout(line) } } }
        io.execute { pumpLines(proc.errorStream) { line -> Log.w(TAG, line); main.post { listener?.onStderr(line) } } }
        io.execute {
            val code = proc.waitFor()
            main.post {
                if (process === proc) {
                    process = null
                    stdin = null
                }
                listener?.onExit(code)
            }
        }
    }

    fun send(line: String) {
        val out = stdin ?: throw IllegalStateException("agent is not running")
        writer.execute {
            try {
                synchronized(out) {
                    out.write((line + "\n").toByteArray())
                    out.flush()
                }
            } catch (e: Exception) {
                Log.e(TAG, "write failed", e)
            }
        }
    }

    @Synchronized
    fun stop() {
        val proc = process ?: return
        try { stdin?.close() } catch (_: Exception) {}
        io.execute {
            // Closing stdin asks the host to dispose and exit; force it if it hangs.
            Thread.sleep(1500)
            if (proc.isAlive) proc.destroyForcibly()
        }
    }

    /** Splits on LF only: pi's JSON may contain U+2028/U+2029 inside strings. */
    private fun pumpLines(input: InputStream, onLine: (String) -> Unit) {
        val buf = ByteArray(64 * 1024)
        val pending = java.io.ByteArrayOutputStream()
        try {
            while (true) {
                val n = input.read(buf)
                if (n < 0) break
                var start = 0
                for (i in 0 until n) {
                    if (buf[i] == '\n'.code.toByte()) {
                        pending.write(buf, start, i - start)
                        onLine(pending.toString(Charsets.UTF_8.name()).removeSuffix("\r"))
                        pending.reset()
                        start = i + 1
                    }
                }
                pending.write(buf, start, n - start)
            }
            if (pending.size() > 0) onLine(pending.toString(Charsets.UTF_8.name()))
        } catch (_: Exception) {
        }
    }

    /** Unpacks assets/agent.zip into [dest] whenever assets/agent.stamp changes. */
    private fun extractAssets(context: Context, dest: File) {
        val stamp = context.assets.open("agent.stamp").use { it.readBytes().decodeToString() }
        val current = File(dest, ".stamp")
        if (current.exists() && current.readText() == stamp) return
        // Unpack beside dest and swap, so a killed extraction never leaves a half tree.
        val staging = File(dest.parentFile, "${dest.name}.new")
        staging.deleteRecursively()
        staging.mkdirs()
        val root = staging.canonicalPath + File.separator
        ZipInputStream(context.assets.open("agent.zip").buffered(256 * 1024)).use { zip ->
            val buf = ByteArray(64 * 1024)
            while (true) {
                val entry = zip.nextEntry ?: break
                val file = File(staging, entry.name)
                if (!file.canonicalPath.startsWith(root)) throw SecurityException("bad zip entry ${entry.name}")
                if (entry.isDirectory) {
                    file.mkdirs()
                } else {
                    file.parentFile?.mkdirs()
                    file.outputStream().use { out ->
                        while (true) {
                            val n = zip.read(buf)
                            if (n < 0) break
                            out.write(buf, 0, n)
                        }
                    }
                }
            }
        }
        File(staging, ".stamp").writeText(stamp)
        dest.deleteRecursively()
        if (!staging.renameTo(dest)) throw IllegalStateException("could not install agent bundle")
    }

    /**
     * Node only trusts its bundled Mozilla roots and Android's system CAs. User-installed CAs are deliberately not
     * exported by default (NET-02): Android apps do not trust them unless they opt in, and a user CA added by malware
     * or a proxy profile would otherwise let Node read the router key and every other TLS answer. Set
     * GRIPHUB_TRUST_USER_CAS=1 (or create <filesDir>/trust-user-cas) to include them, for an enterprise proxy the
     * user really chose. Same for the git/curl bundle, which shares the file.
     */
    private fun exportTrustedCerts(context: Context, dest: File) {
        try {
            val trustUser = System.getenv("GRIPHUB_TRUST_USER_CAS") == "1" ||
                File(context.filesDir, "trust-user-cas").exists()
            val store = KeyStore.getInstance("AndroidCAStore").apply { load(null) }
            val encoder = Base64.getMimeEncoder(64, "\n".toByteArray())
            val pem = StringBuilder()
            for (alias in store.aliases()) {
                // Android names user-installed roots "user:<subject>"; everything else in this store is a system root.
                if (!trustUser && alias.startsWith("user:")) continue
                val cert = store.getCertificate(alias) as? X509Certificate ?: continue
                pem.append("-----BEGIN CERTIFICATE-----\n")
                    .append(encoder.encodeToString(cert.encoded))
                    .append("\n-----END CERTIFICATE-----\n")
            }
            dest.writeText(pem.toString())
        } catch (e: Exception) {
            Log.e(TAG, "could not export CA certificates", e)
        }
    }

    /** Exposes lib<name>.so under its real name so pi and the shell find it on PATH. */
    private fun linkBinaries(nativeDir: File, binDir: File, gitExecDir: File) {
        val bins = mapOf(
            "node" to "libnode.so",
            "rg" to "librg.so",
            "fd" to "libfd.so",
            "git" to "libgit.so",
            "ssh" to "libssh_cli.so",
            "ssh-keygen" to "libssh_keygen.so",
            "scp" to "libscp_cli.so",
            "rsync" to "librsync_cli.so",
            "curl" to "libcurl_cli.so",
            "proot" to "libproot.so",
            "box" to "libbox.so",
            "llama-server" to "libllama-server.so",
        )
        // git runs these by name from GIT_EXEC_PATH; the dashed builtins are
        // git itself, dispatched on argv[0].
        val gitExec = mapOf(
            "git" to "libgit.so",
            "git-remote-http" to "libgit_remote_http.so",
            "git-remote-https" to "libgit_remote_http.so",
            "git-remote-ftp" to "libgit_remote_http.so",
            "git-remote-ftps" to "libgit_remote_http.so",
            "git-upload-pack" to "libgit.so",
            "git-receive-pack" to "libgit.so",
            "git-upload-archive" to "libgit.so",
        )
        for ((dir, names) in listOf(binDir to bins, gitExecDir to gitExec)) {
            dir.mkdirs()
            for ((name, lib) in names) {
                val target = File(nativeDir, lib)
                val link = File(dir, name)
                link.delete()
                if (target.exists()) Os.symlink(target.path, link.path)
            }
        }
    }
}
