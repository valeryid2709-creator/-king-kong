package com.rickandprime

import android.annotation.SuppressLint
import android.app.Activity
import android.os.Bundle
import android.webkit.JavascriptInterface
import android.webkit.WebChromeClient
import android.webkit.WebView
import android.webkit.WebViewClient

class MainActivity : Activity() {
    @SuppressLint("SetJavaScriptEnabled")
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.statusBarColor = android.graphics.Color.rgb(7, 10, 20)
        window.navigationBarColor = android.graphics.Color.rgb(7, 10, 20)

        val webView = WebView(this).apply {
            setBackgroundColor(android.graphics.Color.rgb(7, 10, 20))
            settings.javaScriptEnabled = true
            settings.domStorageEnabled = true
            // The only file loaded is the menu packaged in app/src/main/assets.
            settings.allowFileAccess = true
            settings.allowContentAccess = false
            webChromeClient = WebChromeClient()
            webViewClient = WebViewClient()
            addJavascriptInterface(MenuBridge(), "NativeApp")
            loadUrl("file:///android_asset/index.html")
        }
        setContentView(webView)
    }

    inner class MenuBridge {
        @JavascriptInterface
        fun exitApp() {
            runOnUiThread { finish() }
        }
    }

    @Deprecated("Deprecated in Android API")
    override fun onBackPressed() {
        finish()
    }
}
