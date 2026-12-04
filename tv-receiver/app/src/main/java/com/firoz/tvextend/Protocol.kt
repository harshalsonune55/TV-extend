package com.firoz.tvextend

/**
 * Wire format shared with the Mac sender (see WireProtocol.swift).
 *
 * Every message: [type: u8][payloadLength: u32 big-endian][payload]
 *
 *   Mac -> TV
 *     HELLO (0x01)  width u16, height u16, fps u8
 *     FRAME (0x02)  flags u8 (bit0 = keyframe), ptsMicros u64, H.264 Annex-B bytes
 *   TV -> Mac
 *     KEYFRAME_REQUEST (0x10)  empty
 */
object Protocol {
    const val SERVICE_TYPE = "_tvextend._tcp"
    const val PORT = 47800

    const val TYPE_HELLO = 0x01
    const val TYPE_FRAME = 0x02
    const val TYPE_KEYFRAME_REQUEST = 0x10

    const val MAX_PAYLOAD = 16 * 1024 * 1024
}
