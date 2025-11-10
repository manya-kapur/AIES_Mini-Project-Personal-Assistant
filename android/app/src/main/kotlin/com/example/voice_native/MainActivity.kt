package com.example.voice_native

import android.Manifest
import android.app.*
import android.content.*
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.ContactsContract
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import android.util.Log
import androidx.core.app.ActivityCompat
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.*

class MainActivity : FlutterActivity() {

    private val CHANNEL = "app/native"
    private val REQ_MIC = 1001
    private val REQ_NOTIF = 1002

    private var speechRecognizer: SpeechRecognizer? = null
    private var recognizerIntent: Intent? = null

    private val notifChannelId = "assistant"
    private val notifIdPreview = 1001

    // Keep a channel ref we can call from permission callbacks
    private var methodChannel: MethodChannel? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        methodChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
        ensureNotificationChannel()

        methodChannel!!.setMethodCallHandler { call, result ->
            when (call.method) {
                "startSpeech" -> {
                    startSpeech()
                    result.success(null)
                }
                "callNumber" -> {
                    val phone = (call.argument<String>("phone") ?: "").trim()
                    openDialer(phone)
                    result.success(null)
                }
                "sendSms" -> {
                    val phone = (call.argument<String>("phone") ?: "").trim()
                    val message = (call.argument<String>("message") ?: "").trim()
                    openSms(phone, message)
                    result.success(null)
                }
                "openWhatsApp" -> {
                    val phone = (call.argument<String>("phone") ?: "").trim()
                    val message = (call.argument<String>("message") ?: "").trim()
                    openWhatsApp(phone, message)
                    result.success(null)
                }
                "resolveContact" -> {
                    val name = (call.argument<String>("name") ?: "").trim()
                    val (ok, number) = resolveContactNumberByName(name)
                    val payload = mapOf("ok" to ok, "name" to name, "number" to (number ?: ""))
                    methodChannel?.invokeMethod("onContactResolved", payload)
                    result.success(null)
                }
                "setAlarmInMinutes" -> {
                    val minutes = call.argument<Int>("minutes") ?: 0
                    val message = call.argument<String>("message") ?: "Reminder"
                    scheduleAlarmInMinutes(minutes, message)
                    result.success(null)
                }
                "setAlarmAt" -> {
                    val hour = call.argument<Int>("hour") ?: 0
                    val minute = call.argument<Int>("minute") ?: 0
                    val message = call.argument<String>("message") ?: "Reminder"
                    scheduleAlarmAt(hour, minute, message)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    // -------------------- Speech --------------------

    private fun startSpeech() {
        if (ActivityCompat.checkSelfPermission(this, Manifest.permission.RECORD_AUDIO)
            != PackageManager.PERMISSION_GRANTED
        ) {
            ActivityCompat.requestPermissions(this, arrayOf(Manifest.permission.RECORD_AUDIO), REQ_MIC)
            return
        }
        if (!SpeechRecognizer.isRecognitionAvailable(this)) {
            methodChannel?.invokeMethod("onSpeechError", mapOf("error" to "Speech recognizer not available"))
            return
        }
        if (speechRecognizer == null) {
            speechRecognizer = SpeechRecognizer.createSpeechRecognizer(this)
            speechRecognizer?.setRecognitionListener(object : RecognitionListener {
                override fun onReadyForSpeech(params: Bundle?) {}
                override fun onBeginningOfSpeech() {}
                override fun onRmsChanged(rmsdB: Float) {}
                override fun onBufferReceived(buffer: ByteArray?) {}
                override fun onEndOfSpeech() {}
                override fun onError(error: Int) {
                    methodChannel?.invokeMethod("onSpeechError", mapOf("error" to "code $error"))
                }
                override fun onResults(results: Bundle?) {
                    val data = results?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
                    val text = data?.firstOrNull() ?: ""
                    methodChannel?.invokeMethod("onSpeechResult", mapOf("text" to text))
                }
                override fun onPartialResults(partialResults: Bundle?) {}
                override fun onEvent(eventType: Int, params: Bundle?) {}
            })
        }
        if (recognizerIntent == null) {
            recognizerIntent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
                putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
                putExtra(RecognizerIntent.EXTRA_LANGUAGE, Locale.getDefault())
                putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 1)
            }
        }
        speechRecognizer?.startListening(recognizerIntent)
    }

    // -------------------- Deep links / Intents --------------------

    private fun openDialer(phone: String) {
        try {
            val uri = Uri.parse("tel:$phone")
            val intent = Intent(Intent.ACTION_DIAL, uri)
            startActivity(intent)
        } catch (e: Exception) {
            Log.e("VoiceNative", "openDialer error", e)
        }
    }

    private fun openSms(phone: String, message: String) {
        try {
            val intent = Intent(Intent.ACTION_VIEW).apply {
                data = Uri.parse("smsto:$phone")
                putExtra("sms_body", message)
            }
            startActivity(intent)
        } catch (e: Exception) {
            Log.e("VoiceNative", "openSms error", e)
        }
    }

    private fun isWhatsAppInstalled(): Boolean {
        return try {
            packageManager.getPackageInfo("com.whatsapp", 0)
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun openWhatsApp(phoneE164: String, message: String) {
        try {
            if (isWhatsAppInstalled()) {
                val uri = Uri.parse("https://wa.me/$phoneE164?text=${Uri.encode(message)}")
                val intent = Intent(Intent.ACTION_VIEW, uri).apply {
                    `package` = "com.whatsapp"
                }
                startActivity(intent)
            } else {
                val uri = Uri.parse("https://web.whatsapp.com/send?phone=$phoneE164&text=${Uri.encode(message)}")
                startActivity(Intent(Intent.ACTION_VIEW, uri))
            }
        } catch (e: Exception) {
            Log.e("VoiceNative", "openWhatsApp error", e)
        }
    }

    // -------------------- Contacts --------------------

    private fun resolveContactNumberByName(name: String): Pair<Boolean, String?> {
        if (ActivityCompat.checkSelfPermission(this, Manifest.permission.READ_CONTACTS)
            != PackageManager.PERMISSION_GRANTED
        ) {
            // Do not prompt here; just fail gracefully so the Flutter UI can continue
            return Pair(false, null)
        }
        return try {
            val uri = ContactsContract.CommonDataKinds.Phone.CONTENT_URI
            val projection = arrayOf(
                ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME,
                ContactsContract.CommonDataKinds.Phone.NUMBER
            )
            val selection = "${ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME} LIKE ?"
            val args = arrayOf("%$name%")
            contentResolver.query(uri, projection, selection, args, null).use { cursor ->
                if (cursor != null && cursor.moveToFirst()) {
                    val number =
                        cursor.getString(cursor.getColumnIndexOrThrow(ContactsContract.CommonDataKinds.Phone.NUMBER))
                    return Pair(true, number)
                }
            }
            Pair(false, null)
        } catch (e: Exception) {
            Log.e("VoiceNative", "resolveContactNumberByName error", e)
            Pair(false, null)
        }
    }

    // -------------------- Reminders (Alarm -> Broadcast -> Notification) --------------------

    private fun ensureNotificationChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                notifChannelId,
                "Assistant",
                NotificationManager.IMPORTANCE_HIGH
            ).apply { description = "Assistant reminders" }
            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            nm.createNotificationChannel(channel)
        }
        // Ask for notifications on Android 13+ (no preview notification to avoid permission crash)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            if (ActivityCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS)
                != PackageManager.PERMISSION_GRANTED
            ) {
                ActivityCompat.requestPermissions(this, arrayOf(Manifest.permission.POST_NOTIFICATIONS), REQ_NOTIF)
            }
        }
    }

    private fun scheduleAlarmInMinutes(minutes: Int, message: String) {
        val triggerAt = System.currentTimeMillis() + minutes * 60_000L
        scheduleAlarm(triggerAt, message)
    }

    private fun scheduleAlarmAt(hour: Int, minute: Int, message: String) {
        val cal = Calendar.getInstance().apply {
            set(Calendar.HOUR_OF_DAY, hour)
            set(Calendar.MINUTE, minute)
            set(Calendar.SECOND, 0)
            set(Calendar.MILLISECOND, 0)
            if (timeInMillis <= System.currentTimeMillis()) {
                add(Calendar.DAY_OF_YEAR, 1)
            }
        }
        scheduleAlarm(cal.timeInMillis, message)
    }

    private fun scheduleAlarm(triggerAtMillis: Long, message: String) {
        val intent = Intent(this, ReminderReceiver::class.java).apply {
            putExtra("message", message)
        }
        val pending = PendingIntent.getBroadcast(
            this,
            (Math.random() * 100000).toInt(),
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        val am = getSystemService(Context.ALARM_SERVICE) as AlarmManager
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            am.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, triggerAtMillis, pending)
        } else {
            am.setExact(AlarmManager.RTC_WAKEUP, triggerAtMillis, pending)
        }
    }

    // -------------------- Permission callback --------------------

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == REQ_MIC) {
            val granted = grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED
            if (!granted) {
                methodChannel?.invokeMethod("onPermissionDenied", null)
            } else {
                // Try starting speech again immediately
                startSpeech()
            }
        }
        // For notifications we don't need to report anything; the app just works without it
    }
}
