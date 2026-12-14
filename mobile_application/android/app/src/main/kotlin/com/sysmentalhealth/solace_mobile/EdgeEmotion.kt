package com.sysmentalhealth.solace_mobile

import ai.onnxruntime.*
import io.flutter.plugin.common.MethodChannel
import android.os.Handler
import android.os.Looper
import java.io.File
import java.nio.*
import java.text.Normalizer
import java.util.concurrent.Executors
import org.json.JSONObject
import kotlin.math.*

/** Serialized CPU inference. The only inputs are verified app files and in-memory samples. */
internal class EdgeEmotion {
    private val worker = Executors.newSingleThreadExecutor()
    private val ui = Handler(Looper.getMainLooper())
    private val env by lazy { OrtEnvironment.getEnvironment() }
    private val nets = mutableMapOf<String, OrtSession>()
    private var root: File? = null
    private var tokenizer: WordPieces? = null
    private var frontend: Mel? = null

    fun attach(channel: MethodChannel) {
        channel.setMethodCallHandler { call, result ->
            worker.execute {
                try {
                    val answer: Any? = when (call.method) {
                        "close" -> release()
                        "sha256" -> {
                            // Stream on the worker using Android's optimized digest provider.
                            val digest = java.security.MessageDigest.getInstance("SHA-256")
                            val buffer = ByteArray(128 * 1024)
                            File(requireNotNull(call.argument<String>("path"))).inputStream().use { stream ->
                                while (true) {
                                    val count = stream.read(buffer)
                                    if (count < 0) break
                                    digest.update(buffer, 0, count)
                                }
                            }
                            digest.digest()
                        }
                        "read" -> {
                            val dir = File(requireNotNull(call.argument<String>("dir")))
                            if (dir != root) { release(); root = dir }
                            read(dir, call.argument<String>("text").orEmpty(), call.argument<ByteArray>("pcm"),
                                call.argument<FloatArray>("face"))
                        }
                        else -> error("Unsupported operation")
                    }
                    ui.post { result.success(answer) }
                } catch (_: Exception) {
                    release()
                    ui.post { result.error("edge", "Local reading unavailable", null) }
                } catch (_: LinkageError) {
                    ui.post { result.error("edge", "Local runtime unavailable", null) }
                }
            }
        }
    }

    private fun release(): Boolean {
        nets.values.forEach { it.close() }
        nets.clear()
        tokenizer = null
        frontend = null
        root = null
        return true
    }

    fun dispose() {
        worker.execute { release() }
        worker.shutdown()
    }

    private fun net(name: String) = nets.getOrPut(name) {
        OrtSession.SessionOptions().use { opts ->
            opts.setIntraOpNumThreads(2)
            if (name == "w7") {
                opts.setCPUArenaAllocator(false)
                opts.setMemoryPatternOptimization(false)
            }
            env.createSession(File(requireNotNull(root), "$name.onnx").path, opts)
        }
    }

    private fun floats(v: FloatArray, vararg shape: Long) =
        OnnxTensor.createTensor(env, FloatBuffer.wrap(v), shape)
    private fun longs(v: LongArray, vararg shape: Long) =
        OnnxTensor.createTensor(env, LongBuffer.wrap(v), shape)

    private fun run(name: String, vararg pairs: Pair<String,OnnxTensor>): List<FloatArray> {
        try {
            net(name).run(mapOf(*pairs)).use { outputs ->
                return (0 until outputs.size()).map { index ->
                    val buf = (outputs[index] as OnnxTensor).floatBuffer
                    FloatArray(buf.remaining()).also { buf.get(it) }
                }
            }
        } finally {
            pairs.forEach { it.second.close() }
        }
    }

    private fun read(dir: File, text: String, pcm: ByteArray?, face: FloatArray?): List<List<FloatArray>> {
        val audio = if (pcm == null) null else {
            require(pcm.size in 2..384000 && pcm.size % 2 == 0)
            val mel = frontend ?: Mel(File(dir,"mel.npy")).also { frontend = it }
            val frames = max(1L, pcm.size / 640L)
            run("w7","mel" to floats(mel.compute(pcm),1,80,3000),
                "frames" to longs(longArrayOf(frames),1)).single()
        }
        val ids = if (text.isBlank()) emptyList() else {
            val tok = tokenizer ?: WordPieces(File(dir,"tokenizer.json")).also { tokenizer = it }
            tok.encode(text)
        }
        // V-only is an auxiliary display estimate. Never substitute it for a journal reading.
        if (audio == null && ids.isEmpty()) {
            if (face == null) return emptyList()
            require(face.size == 1400 && face.all { it.isFinite() })
            return listOf(run("heads","a" to floats(FloatArray(1536),1,1536),
                "t" to floats(FloatArray(384),1,384),"v" to floats(face,1,1400),
                "mask" to floats(floatArrayOf(0f,0f,1f),1,3)))
        }
        require(face == null || (audio != null && face.size == 1400 && face.all { it.isFinite() }))
        return (if (audio == null) ids.indices else 0..0).map { i ->
            val words = ids.getOrNull(i)?.let { row ->
                run("m5","ids" to longs(row,1,128),
                    "mask" to longs(LongArray(128) { if (row[it] == 0L) 0L else 1L },1,128)).single()
            }
            val mask = floatArrayOf(if (audio == null) 0f else 1f, if (words == null) 0f else 1f,
                if (face == null) 0f else 1f)
            run("heads","a" to floats(audio ?: FloatArray(1536),1,1536),
                "t" to floats(words ?: FloatArray(384),1,384),
                "v" to floats(face ?: FloatArray(1400),1,1400),"mask" to floats(mask,1,3))
        }
    }
}

/** Uncased MiniLM BERT normalization and greedy longest-prefix WordPiece. */
private class WordPieces(file: File) {
    private val vocab = JSONObject(file.readText()).getJSONObject("model").getJSONObject("vocab")
    private val split = Regex("""[\p{P}!-/:-@\[-\x60{-~\p{IsHan}]|[^\s\p{P}!-/:-@\[-\x60{-~\p{IsHan}]+""")
    fun encode(text: String): List<LongArray> {
        val input = Normalizer.normalize(text.lowercase(), Normalizer.Form.NFD)
            .replace(Regex("""\p{Mn}"""),"").replace(Regex("""[\p{Z}\s]""")," ")
            .replace(Regex("""\p{C}"""),"")
        val all = mutableListOf<Long>()
        for (match in split.findAll(input)) {
            val word = match.value
            val pieces = mutableListOf<Long>()
            var start = 0
            while (start < word.length && word.length <= 100) {
                var end = word.length
                while (end > start) {
                    val token = (if (start > 0) "##" else "") + word.substring(start,end)
                    if (vocab.has(token)) { pieces.add(vocab.getLong(token)); break }
                    end--
                }
                if (end == start) break
                start = end
            }
            if (start != word.length) all.add(100L) else all.addAll(pieces)
        }
        return all.chunked(126).map { chunk ->
            LongArray(128).apply {
                this[0] = 101L
                chunk.forEachIndexed { i, id -> this[i+1] = id }
                this[chunk.size+1] = 102L
            }
        }
    }
}

/** Periodic Hann, centered 400-point mixed-radix FFT, hop 160. Skip zero-padded frames. */
private class Mel(file: File) {
    private val filters = FloatArray(201*80)
    private val c = DoubleArray(400) { cos(2*PI*it/400) }
    private val s = DoubleArray(400) { -sin(2*PI*it/400) }
    private val x = DoubleArray(400)
    private val re = DoubleArray(400)
    private val im = DoubleArray(400)
    private val r = DoubleArray(5)
    private val h = DoubleArray(5)
    init {
        val bytes = file.readBytes()
        ByteBuffer.wrap(bytes, bytes.size-4*filters.size,4*filters.size)
            .order(ByteOrder.LITTLE_ENDIAN).asFloatBuffer().get(filters)
    }

    private fun fft(src: Int, stride: Int, dst: Int, n: Int) {
        if (n == 1) { re[dst] = x[src]; im[dst] = 0.0; return }
        val radix = if (n%2 == 0) 2 else 5
        val m = n/radix
        for (j in 0 until radix) fft(src+j*stride,stride*radix,dst+j*m,m)
        for (k in 0 until m) {
            for (j in 0 until radix) {
                r[j] = re[dst+j*m+k]
                h[j] = im[dst+j*m+k]
            }
            for (p in 0 until radix) {
                val bin = k+p*m
                var real = r[0]
                var imag = h[0]
                for (j in 1 until radix) {
                    val t = (bin*j*stride)%400
                    real += r[j]*c[t]-h[j]*s[t]
                    imag += r[j]*s[t]+h[j]*c[t]
                }
                re[dst+bin] = real
                im[dst+bin] = imag
            }
        }
    }

    fun compute(pcm: ByteArray): FloatArray {
        val samples = ByteBuffer.wrap(pcm).order(ByteOrder.LITTLE_ENDIAN).asShortBuffer()
        val out = FloatArray(80*3000) { -10f }
        val bins = FloatArray(80)
        var high = -10f
        for (frame in 0 until min(3000,(samples.limit()+359)/160)) {
            for (i in x.indices) {
                val idx = abs(frame*160+i-200)
                x[i] = if (idx < samples.limit()) samples.get(idx)*(1-c[i])/65536.0 else 0.0
            }
            fft(0,1,0,400)
            bins.fill(0f)
            for (i in 0..200) {
                val power = (re[i]*re[i]+im[i]*im[i]).toFloat()
                for (b in 0..79) bins[b] += power*filters[i*80+b]
            }
            for (b in 0..79) {
                val v = log10(max(1e-10f,bins[b]))
                out[b*3000+frame] = v
                high = max(high,v)
            }
        }
        for (i in out.indices) out[i] = (max(out[i],high-8f)+4f)/4f
        return out
    }
}
