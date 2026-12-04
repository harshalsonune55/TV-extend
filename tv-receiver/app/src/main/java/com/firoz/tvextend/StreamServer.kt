package com.firoz.tvextend

import android.util.Log
import java.io.BufferedInputStream
import java.io.DataInputStream
import java.io.IOException
import java.io.OutputStream
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket

/**
 * TCP server the Mac connects to. One Mac at a time: a new connection replaces the old one
 * (handy when the Mac app is restarted and the old socket hasn't timed out yet).
 */
class StreamServer(private val port: Int, private val listener: Listener) {

    interface Listener {
        fun onClientConnected(address: String)
        fun onHello(width: Int, height: Int, fps: Int)
        fun onFrame(data: ByteArray, isKeyframe: Boolean, ptsUs: Long)
        fun onClientDisconnected()
    }

    @Volatile private var running = false
    @Volatile private var serverSocket: ServerSocket? = null
    @Volatile private var client: Socket? = null
    private var clientOut: OutputStream? = null
    private val writeLock = Any()

    fun start() {
        if (running) return
        running = true
        Thread({ acceptLoop() }, "tvextend-accept").start()
    }

    fun stop() {
        running = false
        runCatching { serverSocket?.close() }
        runCatching { client?.close() }
        serverSocket = null
        client = null
    }

    /** Ask the Mac for a keyframe (after packet loss or a decoder reset). Never call on the main thread. */
    fun requestKeyframe() {
        synchronized(writeLock) {
            val out = clientOut ?: return
            try {
                out.write(byteArrayOf(Protocol.TYPE_KEYFRAME_REQUEST.toByte(), 0, 0, 0, 0))
                out.flush()
            } catch (e: IOException) {
                Log.w(TAG, "keyframe request failed: ${e.message}")
            }
        }
    }

    private fun acceptLoop() {
        try {
            val ss = ServerSocket()
            ss.reuseAddress = true
            ss.bind(InetSocketAddress(port))
            serverSocket = ss
            Log.i(TAG, "listening on port $port")
            while (running) {
                val socket = try {
                    ss.accept()
                } catch (e: IOException) {
                    break // server closed
                }
                client?.let { old -> runCatching { old.close() } }
                client = socket
                Thread({ handleClient(socket) }, "tvextend-client").start()
            }
        } catch (e: IOException) {
            Log.e(TAG, "server error", e)
        }
    }

    private fun handleClient(socket: Socket) {
        socket.tcpNoDelay = true
        synchronized(writeLock) { clientOut = socket.getOutputStream() }
        listener.onClientConnected(socket.inetAddress?.hostAddress ?: "Mac")

        try {
            val input = DataInputStream(BufferedInputStream(socket.getInputStream(), 256 * 1024))
            while (running && !socket.isClosed) {
                val type = input.readUnsignedByte()
                val length = input.readInt()
                if (length < 0 || length > Protocol.MAX_PAYLOAD) throw IOException("bad length $length")

                when (type) {
                    Protocol.TYPE_HELLO -> {
                        val width = input.readUnsignedShort()
                        val height = input.readUnsignedShort()
                        val fps = input.readUnsignedByte()
                        skipFully(input, length - 5)
                        listener.onHello(width, height, fps)
                    }
                    Protocol.TYPE_FRAME -> {
                        if (length < 9) throw IOException("frame too short")
                        val flags = input.readUnsignedByte()
                        val ptsUs = input.readLong()
                        val data = ByteArray(length - 9)
                        input.readFully(data)
                        listener.onFrame(data, (flags and 1) != 0, ptsUs)
                    }
                    else -> skipFully(input, length)
                }
            }
        } catch (e: IOException) {
            Log.i(TAG, "client ended: ${e.message}")
        } finally {
            runCatching { socket.close() }
            // Only report a disconnect if no newer client has replaced this one.
            if (client === socket) {
                synchronized(writeLock) { clientOut = null }
                client = null
                listener.onClientDisconnected()
            }
        }
    }

    private fun skipFully(input: DataInputStream, count: Int) {
        var left = count
        while (left > 0) {
            val skipped = input.skipBytes(left)
            if (skipped <= 0) throw IOException("stream ended")
            left -= skipped
        }
    }

    companion object {
        private const val TAG = "StreamServer"
    }
}
