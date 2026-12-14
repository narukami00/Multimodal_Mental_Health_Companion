package com.sysmentalhealth.solace_mobile

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.media.AudioDeviceInfo
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioRecord
import android.media.MediaRecorder
import android.media.audiofx.AcousticEchoCanceler
import android.media.audiofx.AudioEffect
import android.media.audiofx.NoiseSuppressor
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Log
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import kotlin.concurrent.thread

class MainActivity : FlutterActivity() {
    private val CONTROL_CHANNEL = "com.sysmentalhealth.solace_mobile/audio_control"
    private val STREAM_CHANNEL = "com.sysmentalhealth.solace_mobile/audio_stream"
    private val PERMISSIONS_CHANNEL = "com.sysmentalhealth.solace_mobile/app_permissions"
    private val USAGE_CHANNEL = "com.sysmentalhealth.solace_mobile/usage_collector"
    private val CAMERA_CONTROL_CHANNEL = "com.sysmentalhealth.solace_mobile/camera_control"
    private val CAMERA_STREAM_CHANNEL = "com.sysmentalhealth.solace_mobile/camera_stream"
    private val FACE_CHANNEL = "com.sysmentalhealth.solace_mobile/face_models"
    private val FILE_CHANNEL = "com.sysmentalhealth.solace_mobile/file_transfer"
    private val QUICK_INBOX_CHANNEL = "com.sysmentalhealth.solace_mobile/quick_inbox"
    private val SECURE_CRYPTO_CHANNEL = "com.sysmentalhealth.solace_mobile/secure_crypto"
    private val KEYSTORE_ALIAS = "solace_local_data_v1"
    private val SAVE_FILE_REQUEST_CODE = 1010
    private val PICK_FILE_REQUEST_CODE = 1011
    private val NOT_IMPLEMENTED = Any()
    private val PERMISSION_REQUEST_CODE = 1002
    private val CAMERA_PERMISSION_REQUEST_CODE = 1003

    private companion object {
        const val TAG = "SolaceAudio"

        // 20 ms is the resolution every VAD threshold is expressed in.
        const val DEFAULT_FRAME_MS = 20
    }

    private var eventSink: EventChannel.EventSink? = null
    private var pendingPermissionResult: MethodChannel.Result? = null
    private var cameraSink: EventChannel.EventSink? = null
    private var pendingCameraResult: MethodChannel.Result? = null
    private val camera: CameraFrameCapture by lazy {
        CameraFrameCapture(this, this, flutterEngine?.renderer) { jpeg -> mainHandler.post { cameraSink?.success(jpeg) } }
    }
    private val mainHandler = Handler(Looper.getMainLooper())
    private var pendingFileResult: MethodChannel.Result? = null
    private var pendingFileBytes: ByteArray? = null
    private val audioManager by lazy {
        getSystemService(Context.AUDIO_SERVICE) as AudioManager
    }

    @Volatile
    private var isRecording = false
    private var audioRecord: AudioRecord? = null
    private var recordingThread: Thread? = null
    private var aec: AcousticEchoCanceler? = null
    private var ns: NoiseSuppressor? = null
    private var aecActive = false

    private var lastSampleRate = 16000
    private var lastFrameMs = DEFAULT_FRAME_MS
    private var resumeAfterPause = false

    private val edgeEmotion = EdgeEmotion()

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        edgeEmotion.attach(MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "solace/edge04"))

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CONTROL_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "hasPermission" -> {
                    val granted = ContextCompat.checkSelfPermission(
                        this,
                        Manifest.permission.RECORD_AUDIO
                    ) == PackageManager.PERMISSION_GRANTED
                    result.success(granted)
                }
                "requestPermission" -> {
                    val granted = ContextCompat.checkSelfPermission(
                        this,
                        Manifest.permission.RECORD_AUDIO
                    ) == PackageManager.PERMISSION_GRANTED
                    if (granted) {
                        result.success(true)
                    } else {
                        pendingPermissionResult = result
                        ActivityCompat.requestPermissions(
                            this,
                            arrayOf(Manifest.permission.RECORD_AUDIO),
                            PERMISSION_REQUEST_CODE
                        )
                    }
                }
                "startRecording" -> {
                    val sampleRate = call.argument<Int>("sampleRate") ?: 16000
                    val frameMs = call.argument<Int>("frameMs") ?: DEFAULT_FRAME_MS
                    val started = startPcmRecording(sampleRate, frameMs)
                    result.success(started)
                }
                "stopRecording" -> {
                    stopPcmRecording()
                    result.success(true)
                }
                "captureInfo" -> result.success(captureInfo())
                "outputRoute" -> result.success(outputRoute())
                else -> result.notImplemented()
            }
        }

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, STREAM_CHANNEL).setStreamHandler(
            object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    eventSink = events
                }

                override fun onCancel(arguments: Any?) {
                    // Keep the sink: Dart restarts capture on resume and would
                    // otherwise have to re-listen, which used to kill capture
                    // permanently (spec §3.3).
                    eventSink = null
                    stopPcmRecording()
                }
            }
        )

        // Optional camera frames for the emotion module. The camera opens only when Dart asks (after the person
        // turned it on), only after the CAMERA permission is granted, and closes when the app is paused.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CAMERA_CONTROL_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "hasPermission" -> result.success(
                    ContextCompat.checkSelfPermission(this, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED,
                )
                "start" -> {
                    if (ContextCompat.checkSelfPermission(this, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED) {
                        camera.start { ok -> mainHandler.post { result.success(ok) } }
                    } else {
                        pendingCameraResult = result
                        ActivityCompat.requestPermissions(
                            this,
                            arrayOf(Manifest.permission.CAMERA),
                            CAMERA_PERMISSION_REQUEST_CODE,
                        )
                    }
                }
                "stop" -> {
                    camera.stop()
                    result.success(true)
                }
                // Where the smooth self view is (a Flutter texture), or null when there is none.
                "previewInfo" -> result.success(camera.previewInfo())
                else -> result.notImplemented()
            }
        }
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, CAMERA_STREAM_CHANNEL).setStreamHandler(
            object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    cameraSink = events
                }

                override fun onCancel(arguments: Any?) {
                    cameraSink = null
                }
            }
        )

        // Backs the permissions page. Android owns these permissions, so the app
        // can only report their real state and send the user to the system
        // screen; it cannot flip them itself.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, PERMISSIONS_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "microphoneGranted" -> {
                    val granted = ContextCompat.checkSelfPermission(
                        this,
                        Manifest.permission.RECORD_AUDIO
                    ) == PackageManager.PERMISSION_GRANTED
                    result.success(granted)
                }
                "cameraGranted" -> {
                    val granted = ContextCompat.checkSelfPermission(
                        this,
                        Manifest.permission.CAMERA
                    ) == PackageManager.PERMISSION_GRANTED
                    result.success(granted)
                }
                "openAppSettings" -> {
                    try {
                        val intent = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                            data = Uri.fromParts("package", packageName, null)
                        }
                        startActivity(intent)
                        result.success(true)
                    } catch (e: Exception) {
                        Log.w(TAG, "could not open app settings: $e")
                        result.success(false)
                    }
                }
                else -> result.notImplemented()
            }
        }

        // Saving and loading a backup of the person's own data through Android's document picker (they choose
        // the place), and restarting the app so every screen reads what was restored or erased.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, FILE_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "save" -> {
                    val bytes = call.argument<ByteArray>("bytes")
                    val name = call.argument<String>("name") ?: "solace-backup.json"
                    if (bytes == null || pendingFileResult != null) {
                        result.success(false)
                    } else {
                        try {
                            pendingFileResult = result
                            pendingFileBytes = bytes
                            val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                                addCategory(Intent.CATEGORY_OPENABLE)
                                type = if (name.endsWith(".pdf")) "application/pdf" else "application/json"
                                putExtra(Intent.EXTRA_TITLE, name)
                            }
                            startActivityForResult(intent, SAVE_FILE_REQUEST_CODE)
                        } catch (e: Exception) {
                            Log.w(TAG, "could not open the save picker: $e")
                            pendingFileResult = null
                            pendingFileBytes = null
                            result.success(false)
                        }
                    }
                }
                "pick" -> {
                    if (pendingFileResult != null) {
                        result.success(null)
                    } else {
                        try {
                            pendingFileResult = result
                            val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                                addCategory(Intent.CATEGORY_OPENABLE)
                                type = "*/*"
                            }
                            startActivityForResult(intent, PICK_FILE_REQUEST_CODE)
                        } catch (e: Exception) {
                            Log.w(TAG, "could not open the file picker: $e")
                            pendingFileResult = null
                            result.success(null)
                        }
                    }
                }
                "restart" -> {
                    val launch = packageManager.getLaunchIntentForPackage(packageName)
                    if (launch == null) {
                        result.success(false)
                    } else {
                        launch.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK)
                        val pending = android.app.PendingIntent.getActivity(
                            this, 0, launch,
                            android.app.PendingIntent.FLAG_IMMUTABLE or android.app.PendingIntent.FLAG_CANCEL_CURRENT
                        )
                        val alarms = getSystemService(Context.ALARM_SERVICE) as android.app.AlarmManager
                        alarms.set(android.app.AlarmManager.RTC, System.currentTimeMillis() + 400, pending)
                        result.success(true)
                        mainHandler.postDelayed({ android.os.Process.killProcess(android.os.Process.myPid()) }, 150)
                    }
                }
                else -> result.notImplemented()
            }
        }

        // Check-ins typed in the home-screen pop-up wait in QuickInbox; the app collects them here and saves them
        // as ordinary check-ins.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, QUICK_INBOX_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "drain" -> result.success(QuickInbox.drain(applicationContext))
                else -> result.notImplemented()
            }
        }

        // Hardware/platform-backed authenticated encryption (AES-256-GCM via AndroidKeyStore) for local sensitive data.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, SECURE_CRYPTO_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "isAvailable" -> {
                    try {
                        getOrCreateSecretKey()
                        result.success(true)
                    } catch (e: Exception) {
                        Log.w(TAG, "Keystore availability check failed: $e")
                        result.success(false)
                    }
                }
                "encrypt" -> {
                    val plaintext = call.argument<ByteArray>("plaintext")
                    val aad = call.argument<ByteArray>("aad")
                    if (plaintext == null) {
                        result.error("bad_args", "plaintext is required", null)
                    } else {
                        try {
                            result.success(encryptBytes(plaintext, aad))
                        } catch (e: Exception) {
                            result.error("encrypt_failed", e.message ?: e.javaClass.simpleName, null)
                        }
                    }
                }
                "decrypt" -> {
                    val ciphertext = call.argument<ByteArray>("ciphertext")
                    val aad = call.argument<ByteArray>("aad")
                    if (ciphertext == null) {
                        result.error("bad_args", "ciphertext is required", null)
                    } else {
                        try {
                            result.success(decryptBytes(ciphertext, aad))
                        } catch (e: Exception) {
                            result.error("decrypt_failed", e.message ?: e.javaClass.simpleName, null)
                        }
                    }
                }
                else -> result.notImplemented()
            }
        }

        // Device usage for the daily behavior row. Reads only the few event types
        // UsageCollector maps; the logic that reduces them lives in Dart.
        val usage = UsageCollector(applicationContext)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, USAGE_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "hasAccess" -> result.success(usage.hasAccess())
                "openAccessSettings" -> {
                    try {
                        startActivity(usage.accessSettingsIntent())
                        result.success(true)
                    } catch (e: Exception) {
                        Log.w(TAG, "could not open usage access settings: $e")
                        result.success(false)
                    }
                }
                "events" -> {
                    val from = call.argument<Number>("from")?.toLong()
                    val to = call.argument<Number>("to")?.toLong()
                    if (from == null || to == null) {
                        result.error("bad_args", "from and to are required", null)
                    } else {
                        // Off the main thread: a day of events can be thousands.
                        thread(start = true, name = "UsageEvents") {
                            val events = try {
                                usage.events(from, to)
                            } catch (e: Exception) {
                                Log.w(TAG, "usage events failed: $e")
                                emptyList()
                            }
                            mainHandler.post { result.success(events) }
                        }
                    }
                }
                "describeApps" -> {
                    val packages = call.argument<List<String>>("packages") ?: emptyList()
                    result.success(usage.describeApps(packages))
                }
                "appIcons" -> {
                    val labels = call.argument<List<String>>("labels") ?: emptyList()
                    Thread {
                        val icons = try {
                            usage.appIconsByLabel(labels)
                        } catch (e: Exception) {
                            Log.w(TAG, "could not load app icons: $e")
                            emptyMap<String, ByteArray>()
                        }
                        runOnUiThread { result.success(icons) }
                    }.start()
                }
                else -> result.notImplemented()
            }
        }

        // The three networks of the on-phone face reading. Everything around them is Dart; see FaceModels.kt.
        // MediaPipe needs Android 7.0 (API 24); on older phones the face reading is simply not available.
        val faceModels = if (Build.VERSION.SDK_INT >= 24) FaceModels(applicationContext) else null
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, FACE_CHANNEL).setMethodCallHandler { call, result ->
            if (faceModels == null) {
                result.success(if (call.method == "load" || call.method == "isLoaded") false else null)
                return@setMethodCallHandler
            }
            // Off the main thread: a network run takes tens of milliseconds, loading takes a second or two.
            thread(start = true, name = "FaceModels") {
                val outcome: Any? = try {
                    when (call.method) {
                        "load" -> faceModels.load(call.argument<String>("dir") ?: "")
                        "isLoaded" -> faceModels.isLoaded()
                        "close" -> { faceModels.close(); true }
                        "decode" -> call.argument<ByteArray>("jpeg")?.let { faceModels.decode(it) }
                        "yunet" -> call.argument<ByteArray>("bgr")?.let { faceModels.runYuNet(it) }
                        "b0" -> call.argument<FloatArray>("input")?.let { faceModels.runB0(it) }
                        "landmarks" -> {
                            val rgb = call.argument<ByteArray>("rgb")
                            val w = call.argument<Int>("w")
                            val h = call.argument<Int>("h")
                            if (rgb != null && w != null && h != null) faceModels.runLandmarker(rgb, w, h) else null
                        }
                        else -> NOT_IMPLEMENTED
                    }
                } catch (t: Throwable) {
                    Log.w(TAG, "face call ${call.method} failed: ${t.javaClass.simpleName}")
                    null
                }
                mainHandler.post {
                    if (outcome === NOT_IMPLEMENTED) result.notImplemented() else result.success(outcome)
                }
            }
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == CAMERA_PERMISSION_REQUEST_CODE) {
            val granted = grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED
            val pending = pendingCameraResult
            pendingCameraResult = null
            if (pending != null) {
                if (granted) camera.start { ok -> mainHandler.post { pending.success(ok) } } else pending.success(false)
            }
        }
        if (requestCode == PERMISSION_REQUEST_CODE) {
            val granted = grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED
            pendingPermissionResult?.success(granted)
            pendingPermissionResult = null
        }
    }

    @Deprecated("Flutter's activity still reports document picks here")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != SAVE_FILE_REQUEST_CODE && requestCode != PICK_FILE_REQUEST_CODE) return
        val result = pendingFileResult ?: return
        val bytes = pendingFileBytes
        pendingFileResult = null
        pendingFileBytes = null
        val uri = data?.data
        if (resultCode != RESULT_OK || uri == null) {
            if (requestCode == SAVE_FILE_REQUEST_CODE) result.success(false) else result.success(null)
            return
        }
        // Off the main thread: a backup can be several megabytes.
        thread(start = true, name = "BackupFile") {
            try {
                if (requestCode == SAVE_FILE_REQUEST_CODE) {
                    contentResolver.openOutputStream(uri, "wt")?.use { it.write(bytes ?: ByteArray(0)) }
                    mainHandler.post { result.success(true) }
                } else {
                    val read = contentResolver.openInputStream(uri)?.use { it.readBytes() }
                    // A real backup is far smaller than this; refuse anything silly rather than fill memory.
                    val usable = if (read != null && read.size <= 64 * 1024 * 1024) read else null
                    mainHandler.post { result.success(usable) }
                }
            } catch (e: Exception) {
                Log.w(TAG, "backup file transfer failed: ${e.javaClass.simpleName}")
                mainHandler.post { if (requestCode == SAVE_FILE_REQUEST_CODE) result.success(false) else result.success(null) }
            }
        }
    }

    override fun onPause() {
        super.onPause()
        resumeAfterPause = isRecording
        if (isRecording) stopPcmRecording()
        camera.stop() // the camera never keeps running in the background
    }

    override fun onResume() {
        super.onResume()
        if (resumeAfterPause) {
            resumeAfterPause = false
            startPcmRecording(lastSampleRate, lastFrameMs)
        }
    }

    private fun startPcmRecording(sampleRate: Int, frameMs: Int): Boolean {
        if (ContextCompat.checkSelfPermission(this, Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
            return false
        }
        if (isRecording) {
            stopPcmRecording()
        }
        lastSampleRate = sampleRate
        lastFrameMs = frameMs

        val channelConfig = AudioFormat.CHANNEL_IN_MONO
        val audioFormat = AudioFormat.ENCODING_PCM_16BIT
        // 16-bit mono = 2 bytes per sample. 20 ms at 16 kHz = 320 samples = 640 bytes.
        val frameBytes = (sampleRate * 2 * frameMs) / 1000
        val minBufferSize = AudioRecord.getMinBufferSize(sampleRate, channelConfig, audioFormat)
        val bufferSize = maxOf(minBufferSize, frameBytes * 4)

        try {
            // Keep normal media audio mode so all audio playback routes to the
            // main loudspeaker with full-frequency fidelity, not through the in-call earpiece.
            audioManager.mode = AudioManager.MODE_NORMAL
            // Loudspeaker unless something is worn on the head: forcing the speaker
            // would override headphones, and the app treats "headset connected" as
            // "no echo", so the two must agree.
            audioManager.isSpeakerphoneOn = outputRoute()["headset"] != true

            var record = try {
                AudioRecord(
                    MediaRecorder.AudioSource.VOICE_RECOGNITION,
                    sampleRate,
                    channelConfig,
                    audioFormat,
                    bufferSize
                )
            } catch (e: Exception) {
                null
            }
            if (record == null || record.state != AudioRecord.STATE_INITIALIZED) {
                record?.release()
                record = AudioRecord(
                    MediaRecorder.AudioSource.MIC,
                    sampleRate,
                    channelConfig,
                    audioFormat,
                    bufferSize
                )
            }
            audioRecord = record
            if (record == null || record.state != AudioRecord.STATE_INITIALIZED) {
                record?.release()
                audioRecord = null
                restoreAudioMode()
                return false
            }

            isRecording = true
            attachEffects(record.audioSessionId)
            logCaptureConfiguration(record)
            record.startRecording()

            recordingThread = thread(start = true, name = "PCM-AudioRecorder") {
                val readBuffer = ByteArray(frameBytes)
                val accumulator = ByteArray(frameBytes * 4)
                val samplesPerFrame = frameBytes / 2
                var filled = 0
                var seq = 0
                while (isRecording) {
                    val read = try {
                        record.read(readBuffer, 0, readBuffer.size)
                    } catch (e: IllegalStateException) {
                        Log.w(TAG, "read failed: $e")
                        -1
                    }
                    if (read < 0) break
                    if (read == 0) continue

                    // Emit only complete frames: a short frame would make every
                    // millisecond count in Dart device-dependent.
                    var consumed = 0
                    while (consumed < read) {
                        val take = minOf(frameBytes - filled, read - consumed)
                        System.arraycopy(readBuffer, consumed, accumulator, filled, take)
                        filled += take
                        consumed += take
                        if (filled == frameBytes) {
                            val chunk = accumulator.copyOf(frameBytes)
                            val frameSeq = seq
                            val sampleOffset = frameSeq * samplesPerFrame
                            mainHandler.post {
                                eventSink?.success(
                                    mapOf(
                                        "seq" to frameSeq,
                                        "samples" to sampleOffset,
                                        "pcm" to chunk
                                    )
                                )
                            }
                            seq++
                            filled = 0
                        }
                    }
                }

                try {
                    record.stop()
                } catch (_: Exception) {}
                releaseEffects()
                try {
                    record.release()
                } catch (_: Exception) {}
                audioRecord = null
                restoreAudioMode()
            }

            return true
        } catch (e: Exception) {
            Log.e(TAG, "startRecording failed", e)
            isRecording = false
            audioRecord?.release()
            audioRecord = null
            releaseEffects()
            restoreAudioMode()
            return false
        }
    }

    private fun stopPcmRecording() {
        isRecording = false
        recordingThread?.join(500)
        recordingThread = null
    }

    /**
     * Query, do not blindly enable: the platform may already have inserted an
     * AEC for VOICE_COMMUNICATION, and a second one double-processes the signal
     * (pumping, hollow near-end).
     */
    private fun attachEffects(sessionId: Int) {
        aecActive = false
        if (AcousticEchoCanceler.isAvailable()) {
            try {
                val effect = AcousticEchoCanceler.create(sessionId)
                if (effect != null) {
                    aec = effect
                    if (!effect.enabled) effect.enabled = true
                    aecActive = effect.enabled
                }
            } catch (e: Exception) {
                Log.w(TAG, "AcousticEchoCanceler unavailable: $e")
            }
        }
        if (NoiseSuppressor.isAvailable()) {
            try {
                val effect = NoiseSuppressor.create(sessionId)
                if (effect != null) {
                    ns = effect
                    if (!effect.enabled) effect.enabled = true
                }
            } catch (e: Exception) {
                Log.w(TAG, "NoiseSuppressor unavailable: $e")
            }
        }
        // ponytail: the effect handles are held until stop, not released right
        // after create(). Releasing an effect we created tears it down on most
        // devices, which silently disables the very thing we just enabled.
    }

    private fun releaseEffects() {
        try {
            aec?.release()
        } catch (_: Exception) {}
        aec = null
        try {
            ns?.release()
        } catch (_: Exception) {}
        ns = null
        aecActive = false
    }

    /**
     * Ground truth for "is AEC actually engaged on this device?". getEffects()
     * includes platform-inserted effects; getClientFormat() may differ from the
     * device format because the platform resamples. Shipped in release builds:
     * without this line nobody can tell which echo regime the app is in.
     */
    private fun logCaptureConfiguration(record: AudioRecord) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.N) return
        try {
            val config = audioManager.activeRecordingConfigurations
                .firstOrNull { it.clientAudioSessionId == record.audioSessionId }
                ?: audioManager.activeRecordingConfigurations.firstOrNull()
            val hasAec = config?.effects?.any { it.type == AudioEffect.EFFECT_TYPE_AEC } ?: false
            val hasNs = config?.effects?.any { it.type == AudioEffect.EFFECT_TYPE_NS } ?: false
            Log.i(
                TAG,
                "capture session=${record.audioSessionId} aec=$aecActive effectsAec=$hasAec " +
                    "effectsNs=$hasNs clientRate=${config?.clientFormat?.sampleRate} " +
                    "deviceRate=${config?.format?.sampleRate}"
            )
        } catch (e: Exception) {
            Log.w(TAG, "capture configuration probe failed: $e")
        }
    }

    /**
     * Is the audio going to something worn on the head rather than the phone's
     * loudspeaker? Only then can the microphone stay open while the assistant
     * talks: through a loudspeaker the phone hears its own voice a few
     * centimetres away and cannot tell it from the person.
     */
    private fun outputRoute(): Map<String, Any?> {
        val headsetTypes = mutableSetOf(
            AudioDeviceInfo.TYPE_WIRED_HEADSET,
            AudioDeviceInfo.TYPE_WIRED_HEADPHONES,
            AudioDeviceInfo.TYPE_BLUETOOTH_A2DP,
            AudioDeviceInfo.TYPE_BLUETOOTH_SCO,
            AudioDeviceInfo.TYPE_USB_HEADSET,
        )
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            headsetTypes.add(AudioDeviceInfo.TYPE_HEARING_AID)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            headsetTypes.add(AudioDeviceInfo.TYPE_BLE_HEADSET)
        }
        val headset = try {
            audioManager.getDevices(AudioManager.GET_DEVICES_OUTPUTS).any { it.type in headsetTypes }
        } catch (e: Exception) {
            Log.w(TAG, "output route probe failed: $e")
            false
        }
        return mapOf("headset" to headset)
    }

    private fun captureInfo(): Map<String, Any?> = mapOf(
        "aec_active" to aecActive,
        "aec_source" to if (aecActive) "platform" else "software-fallback",
        "sample_rate" to lastSampleRate,
        "frame_ms" to lastFrameMs
    )

    private fun restoreAudioMode() {
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                audioManager.clearCommunicationDevice()
            }
            audioManager.isSpeakerphoneOn = false
            audioManager.mode = AudioManager.MODE_NORMAL
        } catch (e: Exception) {
            Log.w(TAG, "could not restore audio mode: $e")
        }
    }

    private fun getOrCreateSecretKey(): SecretKey {
        val keyStore = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        val existing = keyStore.getKey(KEYSTORE_ALIAS, null) as? SecretKey
        if (existing != null) return existing
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        val spec = KeyGenParameterSpec.Builder(
            KEYSTORE_ALIAS,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT
        )
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .setRandomizedEncryptionRequired(true)
            .build()
        generator.init(spec)
        return generator.generateKey()
    }

    private fun encryptBytes(plaintext: ByteArray, aad: ByteArray?): ByteArray {
        val key = getOrCreateSecretKey()
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, key)
        if (aad != null && aad.isNotEmpty()) {
            cipher.updateAAD(aad)
        }
        val iv = cipher.iv
        val ciphertextWithTag = cipher.doFinal(plaintext)
        val out = ByteArray(5 + iv.size + ciphertextWithTag.size)
        out[0] = 'S'.code.toByte()
        out[1] = 'E'.code.toByte()
        out[2] = 'C'.code.toByte()
        out[3] = 1
        out[4] = iv.size.toByte()
        System.arraycopy(iv, 0, out, 5, iv.size)
        System.arraycopy(ciphertextWithTag, 0, out, 5 + iv.size, ciphertextWithTag.size)
        return out
    }

    private fun decryptBytes(envelope: ByteArray, aad: ByteArray?): ByteArray {
        if (envelope.size < 6 ||
            envelope[0] != 'S'.code.toByte() ||
            envelope[1] != 'E'.code.toByte() ||
            envelope[2] != 'C'.code.toByte() ||
            envelope[3] != 1.toByte()
        ) {
            throw IllegalArgumentException("Invalid encrypted envelope header")
        }
        val ivLen = envelope[4].toInt() and 0xFF
        if (ivLen < 12 || envelope.size <= 5 + ivLen) {
            throw IllegalArgumentException("Invalid encrypted envelope IV length")
        }
        val iv = envelope.copyOfRange(5, 5 + ivLen)
        val ciphertextWithTag = envelope.copyOfRange(5 + ivLen, envelope.size)
        val key = getOrCreateSecretKey()
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, iv))
        if (aad != null && aad.isNotEmpty()) {
            cipher.updateAAD(aad)
        }
        return cipher.doFinal(ciphertextWithTag)
    }

    override fun onDestroy() {
        stopPcmRecording()
        releaseEffects()
        camera.release()
        edgeEmotion.dispose()
        super.onDestroy()
    }
}
