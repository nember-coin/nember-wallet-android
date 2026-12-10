package com.place.holder

import androidx.annotation.NonNull;
import io.flutter.embedding.android.FlutterFragmentActivity
import android.content.Intent
import android.os.Bundle
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugins.GeneratedPluginRegistrant
import java.io.File
import java.io.InputStream
import 	java.nio.charset.Charset
import android.os.Build
import android.view.ViewTreeObserver
import android.view.WindowManager
import android.content.ClipData
import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.Context
import android.os.PersistableBundle
class MainActivity: FlutterFragmentActivity() {
    private val CHANNEL = "STACK_WALLET_RESTORE"
    private val clipboardHandler = android.os.Handler(android.os.Looper.getMainLooper())
    private var clipboardListener: ClipboardManager.OnPrimaryClipChangedListener? = null

    var openPath: String? = null
    override fun configureFlutterEngine(@NonNull flutterEngine: FlutterEngine) {
        GeneratedPluginRegistrant.registerWith(flutterEngine)
        val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "getOpenFile" -> {
                    result.success(openPath)
                }
                "resetOpenPath" -> {
                    resetOpenPath()
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }
        // Nember: copy text marked as sensitive, so Android 13+ does not
        // show it in the clipboard preview and keyboards do not keep it, and
        // remove it after 60 s unless something else was copied since.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "org.nember.wallet/clipboard")
            .setMethodCallHandler { call, result ->
                if (call.method == "setSensitive") {
                    val text = call.argument<String>("text") ?: ""
                    val clip = ClipData.newPlainText("", text)
                    val extras = PersistableBundle()
                    if (Build.VERSION.SDK_INT >= 33) {
                        extras.putBoolean(ClipDescription.EXTRA_IS_SENSITIVE, true)
                    } else {
                        extras.putBoolean("android.content.extra.IS_SENSITIVE", true)
                    }
                    clip.description.extras = extras
                    val cm = applicationContext.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
                    clipboardListener?.let { cm.removePrimaryClipChangedListener(it) }
                    clipboardHandler.removeCallbacksAndMessages(null)
                    cm.setPrimaryClip(clip)
                    // Our own copy may also call the listener: ignore calls
                    // in the first second.
                    val setAt = android.os.SystemClock.uptimeMillis()
                    var changedByOthers = false
                    val listener = ClipboardManager.OnPrimaryClipChangedListener {
                        if (android.os.SystemClock.uptimeMillis() - setAt > 1000L) {
                            changedByOthers = true
                        }
                    }
                    clipboardListener = listener
                    cm.addPrimaryClipChangedListener(listener)
                    clipboardHandler.postDelayed({
                        cm.removePrimaryClipChangedListener(listener)
                        clipboardListener = null
                        if (!changedByOthers) {
                            if (Build.VERSION.SDK_INT >= 28) {
                                cm.clearPrimaryClip()
                            } else {
                                cm.setPrimaryClip(ClipData.newPlainText("", ""))
                            }
                        }
                    }, 60_000L)
                    result.success(true)
                } else if (call.method == "looksRooted") {
                    result.success(looksRooted())
                } else {
                    result.notImplemented()
                }
            }
    }

    fun resetOpenPath() {
        openPath = null
    }

    fun readFileDirectlyAsText(fileName: String): String
            = File(fileName).readText(Charsets.UTF_8)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        handleOpenFile(intent)
        // Nember: ignore touches while another app draws over this one
        // (tapjacking: a fake screen on top that makes you tap "Send").
        window.decorView.post { filterObscuredTouches(window.decorView) }
    }

    // Nember: a simple hint, only used for a warning. A rooted phone lets
    // other apps read the wallet's memory and files.
    private fun looksRooted(): Boolean {
        if (Build.TAGS?.contains("test-keys") == true) return true
        val paths = listOf(
            "/system/bin/su", "/system/xbin/su", "/sbin/su", "/su/bin/su",
            "/system/app/Superuser.apk", "/data/adb/magisk", "/data/adb/ksu"
        )
        return paths.any { File(it).exists() }
    }

    private fun filterObscuredTouches(view: android.view.View) {
        view.filterTouchesWhenObscured = true
        if (view is android.view.ViewGroup) {
            for (i in 0 until view.childCount) {
                filterObscuredTouches(view.getChildAt(i))
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        handleOpenFile(intent)
    }

    fun InputStream.readTextAndClose(charset: Charset = Charsets.UTF_8): String {
        return this.bufferedReader(charset).use { it.readText() }
    }

    private fun handleOpenFile(intent: Intent?) {
        val uri = intent?.data
        if (uri != null) {
            var inputStream = this.contentResolver.openInputStream(uri!!)
            val inputAsString = inputStream!!.readTextAndClose()
            openPath = inputAsString
        }
    }
}