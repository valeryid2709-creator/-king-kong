package com.rickandprime

import android.annotation.SuppressLint
import android.app.Activity
import android.os.Bundle
import android.speech.tts.TextToSpeech
import android.speech.tts.Voice
import android.webkit.JavascriptInterface
import android.webkit.WebChromeClient
import android.webkit.WebView
import android.webkit.WebViewClient
import java.util.Locale

class MainActivity : Activity() {
    private var speechEngine: TextToSpeech? = null
    private var speechReady = false
    private var pendingSpeech: String? = null

    @SuppressLint("SetJavaScriptEnabled")
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.statusBarColor = android.graphics.Color.BLACK
        window.navigationBarColor = android.graphics.Color.BLACK
        hideSystemUi()

        speechEngine = TextToSpeech(this) { status ->
            if (status == TextToSpeech.SUCCESS) {
                val engine = speechEngine ?: return@TextToSpeech
                val result = engine.setLanguage(Locale("ru", "RU"))
                if (result != TextToSpeech.LANG_MISSING_DATA &&
                    result != TextToSpeech.LANG_NOT_SUPPORTED
                ) {
                    val russianVoices = engine.voices?.filter {
                        it.locale.language == "ru"
                    } ?: emptyList()
                    val maleVoice = russianVoices.firstOrNull {
                        val name = it.name.lowercase(Locale.ROOT)
                        name.contains("male") || name.contains("man") || name.contains("муж")
                    }
                    val selectedVoice: Voice? = maleVoice ?: russianVoices.firstOrNull()
                    if (selectedVoice != null) engine.voice = selectedVoice
                    engine.setSpeechRate(0.88f)
                    engine.setPitch(0.78f)
                    speechReady = true
                    pendingSpeech?.let {
                        engine.speak(it, TextToSpeech.QUEUE_FLUSH, null, "rick_prime_narrator")
                        pendingSpeech = null
                    }
                }
            }
        }

        val webView = WebView(this).apply {
            setBackgroundColor(android.graphics.Color.rgb(7, 10, 20))
            settings.javaScriptEnabled = true
            settings.domStorageEnabled = true
            settings.allowFileAccess = true
            settings.allowContentAccess = false
            webChromeClient = WebChromeClient()
            webViewClient = WebViewClient()
            addJavascriptInterface(MenuBridge(), "NativeApp")
            loadUrl("file:///android_asset/index.html")
        }
        setContentView(webView)
    }

    override fun onResume() {
        super.onResume()
        hideSystemUi()
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) hideSystemUi()
    }

    @Suppress("DEPRECATION")
    private fun hideSystemUi() {
        window.decorView.systemUiVisibility = (
            android.view.View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY
                or android.view.View.SYSTEM_UI_FLAG_FULLSCREEN
                or android.view.View.SYSTEM_UI_FLAG_HIDE_NAVIGATION
                or android.view.View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN
                or android.view.View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION
                or android.view.View.SYSTEM_UI_FLAG_LAYOUT_STABLE
        )
    }

    inner class MenuBridge {
        @JavascriptInterface
        fun exitApp() {
            runOnUiThread { finish() }
        }

        @JavascriptInterface
        fun speakNarration(text: String) {
            val safeText = text.take(1200)
            runOnUiThread {
                val engine = speechEngine
                if (engine == null || !speechReady) {
                    pendingSpeech = safeText
                } else {
                    engine.speak(safeText, TextToSpeech.QUEUE_FLUSH, null, "rick_prime_narrator")
                }
            }
        }

        @JavascriptInterface
        fun stopNarration() {
            runOnUiThread {
                speechEngine?.stop()
                pendingSpeech = null
            }
        }
    }

    override fun onDestroy() {
        speechEngine?.stop()
        speechEngine?.shutdown()
        speechEngine = null
        super.onDestroy()
    }

    @Deprecated("Deprecated in Android API")
    override fun onBackPressed() {
        finish()
    }
}
