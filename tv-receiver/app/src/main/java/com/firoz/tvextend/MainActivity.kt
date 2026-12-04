package com.firoz.tvextend

import android.app.Activity
import android.os.Build
import android.os.Bundle
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.View
import android.widget.TextView
import java.net.Inet4Address
import java.net.NetworkInterface

class MainActivity : Activity(), SurfaceHolder.Callback, StreamServer.Listener {

    private lateinit var surfaceView: SurfaceView
    private lateinit var statusPanel: View
    private lateinit var statusText: TextView

    private lateinit var server: StreamServer
    private lateinit var advertiser: NsdAdvertiser
    @Volatile private var decoder: VideoDecoder? = null
    @Volatile private var overlayVisible = true

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContentView(R.layout.activity_main)
        surfaceView = findViewById(R.id.video_surface)
        statusPanel = findViewById(R.id.status_panel)
        statusText = findViewById(R.id.status_text)

        server = StreamServer(Protocol.PORT, this)
        advertiser = NsdAdvertiser(this)
        surfaceView.holder.addCallback(this)
        showWaiting()
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) hideSystemUi()
    }

    // ---- Surface lifecycle drives everything: no surface = nothing to draw on ----

    override fun surfaceCreated(holder: SurfaceHolder) {
        decoder = VideoDecoder(holder.surface) {
            // Called on the network thread, so it's safe to write to the socket here.
            server.requestKeyframe()
        }
        server.start()
        advertiser.register("TV Extend (${Build.MODEL})", Protocol.PORT)
    }

    override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {}

    override fun surfaceDestroyed(holder: SurfaceHolder) {
        advertiser.unregister()
        server.stop()
        decoder?.release()
        decoder = null
        showWaiting()
    }

    // ---- StreamServer.Listener (network thread) ----

    override fun onClientConnected(address: String) {
        decoder?.reset()
        runOnUiThread { statusText.text = "Mac connected ($address)\nWaiting for video…" }
    }

    override fun onHello(width: Int, height: Int, fps: Int) {
        decoder?.setVideoSize(width, height)
        runOnUiThread { statusText.text = "Receiving ${width}×$height @ $fps fps…" }
    }

    override fun onFrame(data: ByteArray, isKeyframe: Boolean, ptsUs: Long) {
        val d = decoder ?: return
        d.decode(data, isKeyframe, ptsUs)
        if (isKeyframe && overlayVisible) {
            overlayVisible = false
            runOnUiThread { statusPanel.visibility = View.GONE }
        }
    }

    override fun onClientDisconnected() {
        decoder?.reset()
        showWaiting()
    }

    // ---- UI helpers ----

    private fun showWaiting() {
        val ip = localIpAddress()
        val text = buildString {
            append("Ready. On your Mac, open TV Extend and pick this TV.\n\n")
            if (ip != null) append("Or type this address:  $ip\n")
            append("Port ${Protocol.PORT}")
        }
        overlayVisible = true
        runOnUiThread {
            statusText.text = text
            statusPanel.visibility = View.VISIBLE
        }
    }

    @Suppress("DEPRECATION")
    private fun hideSystemUi() {
        window.decorView.systemUiVisibility = (View.SYSTEM_UI_FLAG_FULLSCREEN
            or View.SYSTEM_UI_FLAG_HIDE_NAVIGATION
            or View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY
            or View.SYSTEM_UI_FLAG_LAYOUT_STABLE
            or View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION
            or View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN)
    }

    private fun localIpAddress(): String? = runCatching {
        NetworkInterface.getNetworkInterfaces().toList()
            .filter { it.isUp && !it.isLoopback }
            .flatMap { it.inetAddresses.toList() }
            .firstOrNull { it is Inet4Address && !it.isLoopbackAddress }
            ?.hostAddress
    }.getOrNull()
}
