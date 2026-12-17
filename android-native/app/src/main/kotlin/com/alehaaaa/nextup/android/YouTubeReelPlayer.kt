package com.alehaaaa.nextup.android

import android.annotation.SuppressLint
import android.graphics.Color
import android.content.Context
import android.view.MotionEvent
import android.widget.FrameLayout
import android.webkit.CookieManager
import android.webkit.RenderProcessGoneDetail
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.viewinterop.AndroidView
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import com.alehaaaa.nextup.android.providers.isYouTubeReelId
import kotlinx.coroutines.delay

internal fun reelPlayerHtml(id: String, origin: String): String {
    require(isYouTubeReelId(id))
    require(Regex("https://[a-z0-9._]+").matches(origin))
    return """
        <!doctype html><meta name="viewport" content="width=device-width, initial-scale=1">
        <meta name="referrer" content="strict-origin-when-cross-origin">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline' https://www.youtube.com https://s.ytimg.com; style-src 'unsafe-inline'; frame-src https://www.youtube.com">
        <style>html,body,#player{background:#000;margin:0;width:100%;height:100%;overflow:hidden}</style>
        <div id="player"></div>
        <script>
        var player, clipReady=false, clipError=0, clipPlaying=false, clipBlocked=false;
        function onYouTubeIframeAPIReady(){
          player = new YT.Player('player',{width:'100%',height:'100%',videoId:'$id',playerVars:{
            origin:'$origin',playsinline:1,controls:1,rel:0,fs:0},events:{
            onReady:function(){clipReady=true;},
            onStateChange:function(e){clipPlaying=e.data===1;},
            onAutoplayBlocked:function(){clipBlocked=true;},
            onError:function(e){clipError=Number(e.data)||1;}
          }});
        }
        </script>
        <script src="https://www.youtube.com/iframe_api"></script>
    """.trimIndent()
}

internal enum class ReelPlayback { Loading, Ready, Playing, Failed }

/**
 * A deliberate vertical swipe in the video picture turns the app page, not a player control.
 * Do not intercept ordinary taps, multi-touch, horizontal seeking, or the controls strip.
 */
private class ReelTouchFrame(context: Context, private val swipe: ((Int) -> Unit)?) : FrameLayout(context) {
    private var startX = 0f
    private var startY = 0f
    private var canStart = false
    private var direction = 0
    private val dp = context.resources.displayMetrics.density
    override fun onInterceptTouchEvent(event: MotionEvent): Boolean {
        if (swipe == null) return false
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                startX = event.x
                startY = event.y
                canStart = event.y < height - 64 * dp
                direction = 0
            }
            MotionEvent.ACTION_POINTER_DOWN, MotionEvent.ACTION_CANCEL -> canStart = false
            MotionEvent.ACTION_MOVE -> if (canStart && event.pointerCount == 1) {
                val y = event.y - startY
                val x = event.x - startX
                if (kotlin.math.abs(y) > 48 * dp && kotlin.math.abs(y) > kotlin.math.abs(x) * 1.7f) {
                    direction = if (y < 0) 1 else -1
                    parent?.requestDisallowInterceptTouchEvent(true)
                    return true
                }
            }
        }
        return false
    }

    override fun onTouchEvent(event: MotionEvent): Boolean {
        if (direction == 0) return super.onTouchEvent(event)
        if (event.actionMasked == MotionEvent.ACTION_UP) {
            val step = direction
            direction = 0
            swipe?.invoke(step)
        } else if (event.actionMasked == MotionEvent.ACTION_CANCEL) direction = 0
        return true
    }
}

@SuppressLint("SetJavaScriptEnabled")
@Composable internal fun YouTubeReelPlayer(id: String, modifier: Modifier, command: Int,
                                         onSwipe: ((Int) -> Unit)?, onPlayback: (ReelPlayback) -> Unit) {
    val context = LocalContext.current
    val currentPlayback by rememberUpdatedState(onPlayback)
    val currentSwipe by rememberUpdatedState(onSwipe)
    val lifecycle by LocalLifecycleOwner.current.lifecycle.currentStateFlow.collectAsState()
    var web by remember(id) { mutableStateOf<WebView?>(null) }
    var finished by remember(id) { mutableStateOf(false) }
    val origin = remember(context) { "https://${context.packageName.lowercase(java.util.Locale.ROOT)}" }
    fun fail() { finished = true; currentPlayback(ReelPlayback.Failed) }
    val view = web
    LaunchedEffect(view, command) {
        if (command > 0) view?.evaluateJavascript(
            "if(window.clipReady && !window.clipError){if(clipPlaying){player.pauseVideo()}else{player.playVideo()}}", null)
    }
    LaunchedEffect(view, lifecycle, finished) {
        if (view == null || finished || lifecycle != Lifecycle.State.RESUMED) {
            view?.evaluateJavascript("if(window.clipReady){player.pauseVideo()}", null)
            view?.onPause()
            return@LaunchedEffect
        }
        view.onResume()
        var probes = 0
        var attempted = false
        while (!finished) {
            view.evaluateJavascript("window.clipError ? -1 : window.clipPlaying ? 2 : window.clipReady ? 1 : 0") { state ->
                if (finished || web !== view) return@evaluateJavascript
                when (state) {
                    "-1" -> fail()
                    "2" -> { attempted = true; currentPlayback(ReelPlayback.Playing) }
                    "1" -> {
                        currentPlayback(ReelPlayback.Ready)
                        if (!attempted) {
                            attempted = true
                            view.evaluateJavascript("if(window.clipReady){player.playVideo()}", null)
                        }
                    }
                    else -> if (probes >= 40 && !attempted) fail()
                }
            }
            probes++
            delay(300)
        }
    }
    val webViewAvailable = remember { runCatching { WebView.getCurrentWebViewPackage() != null }.getOrDefault(false) }
    BoxWithConstraints(modifier) {
        if (!webViewAvailable || maxWidth < 200.dp || maxHeight < 200.dp) {
            LaunchedEffect(Unit) { fail() }
        } else if (!finished) {
            key(id) {
                AndroidView(factory = {
                    ReelTouchFrame(context, onSwipe?.let { { step -> currentSwipe?.invoke(step) } }).apply {
                        val browser = WebView(context).also { player ->
                        player.setBackgroundColor(Color.BLACK)
                        player.settings.apply {
                            javaScriptEnabled = true
                            domStorageEnabled = true
                            allowFileAccess = false
                            allowContentAccess = false
                            setSupportMultipleWindows(false)
                            javaScriptCanOpenWindowsAutomatically = false
                            mediaPlaybackRequiresUserGesture = false
                            mixedContentMode = android.webkit.WebSettings.MIXED_CONTENT_NEVER_ALLOW
                            safeBrowsingEnabled = true
                        }
                        CookieManager.getInstance().setAcceptThirdPartyCookies(player, false)
                        player.webViewClient = object : WebViewClient() {
                            // Only our local document can be the top frame. Third-party scripts
                            // cannot add a native bridge; YouTube's child frame remains intact.
                            override fun shouldOverrideUrlLoading(v: WebView, r: WebResourceRequest): Boolean =
                                r.isForMainFrame || r.url.scheme != "https"
                            override fun onReceivedError(v: WebView, req: WebResourceRequest, error: WebResourceError) {
                                if (req.isForMainFrame) fail()
                            }
                            override fun onReceivedHttpError(v: WebView, req: WebResourceRequest, res: WebResourceResponse) {
                                if (req.isForMainFrame) fail()
                            }
                            override fun onRenderProcessGone(v: WebView, detail: RenderProcessGoneDetail): Boolean {
                                fail()
                                return true
                            }
                        }
                        web = player
                            player.loadDataWithBaseURL(origin, reelPlayerHtml(id, origin), "text/html", "UTF-8", null)
                        }
                        addView(browser, FrameLayout.LayoutParams(-1, -1))
                    }
                }, modifier = Modifier.matchParentSize(), onReset = null, onRelease = { wrapper ->
                    val player = wrapper.getChildAt(0) as WebView
                    if (web === player) web = null
                    wrapper.removeView(player)
                    player.stopLoading()
                    player.destroy()
                })
            }
        }
    }
}
