@pragma once
module nilweb.websocket.challenge

import nil.std.core
import nil.std.collections
import nil.std.text
import nil.std.io.binary
import nil.std.security.base64

const word_mask: i64 = 4294967295 as i64
const handshake_guid: text = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"

fn rotate_left(word: i64, shift: i32) -> i64
    return ((word << shift) | (word >> (32 - shift))) & word_mask
end fn

# RFC 6455 fixes the challenge size at 60 ASCII bytes, so its required SHA-1
# transformation always takes two padded blocks. The protocol authenticates a
# remote peer with TLS independently of this challenge.
pub fn websocket_accept(key: text) -> Result<text, text>
    if key.len() != 24 then return Result.Error("Invalid WebSocket handshake key") end if
    let decoded = nil.std.security::decode_base64_bytes(key)
    if decoded.is_error() or decoded.unwrap().len() != 16 then
        return Result.Error("Invalid WebSocket handshake key")
    end if

    let challenge = nil.std.text::to_bytes(key + handshake_guid)
    let mut padded = new_u8(128, 0 as u8)
    let mut index: i32 = 0
    while index < challenge.len() do
        padded[index] = challenge[index]
        index = index + 1
    end while
    padded[60] = 128 as u8
    padded[126] = 1 as u8
    padded[127] = 224 as u8

    let mut state: array<i64> = [1732584193 as i64, 4023233417 as i64, 2562383102 as i64,
                                 271733878 as i64, 3285377520 as i64]
    let mut words: array<i64> = []
    index = 0
    while index < 80 do
        words.push(0 as i64)
        index = index + 1
    end while
    let mut offset: i64 = 0
    while offset < 128 do
        index = 0
        while index < 16 do
            words[index] = nil.std.io::read_u32_be(padded, offset + ((index as i64) * 4), 128).unwrap()
            index = index + 1
        end while
        while index < 80 do
            words[index] = rotate_left(words[index - 3] ^ words[index - 8] ^ words[index - 14] ^ words[index - 16], 1)
            index = index + 1
        end while
        let mut a = state[0]
        let mut b = state[1]
        let mut c = state[2]
        let mut d = state[3]
        let mut e = state[4]
        index = 0
        while index < 80 do
            let mut expression: i64 = b ^ c ^ d
            let mut round_constant: i64 = 3395469782 as i64
            if index < 20 then
                expression = (b & c) | ((b ^ word_mask) & d)
                round_constant = 1518500249 as i64
            else if index < 40 then
                round_constant = 1859775393 as i64
            else if index < 60 then
                expression = (b & c) | (b & d) | (c & d)
                round_constant = 2400959708 as i64
            end if
            let step = (rotate_left(a, 5) + expression + e + round_constant + words[index]) & word_mask
            e = d
            d = c
            c = rotate_left(b, 30)
            b = a
            a = step
            index = index + 1
        end while
        state[0] = (state[0] + a) & word_mask
        state[1] = (state[1] + b) & word_mask
        state[2] = (state[2] + c) & word_mask
        state[3] = (state[3] + d) & word_mask
        state[4] = (state[4] + e) & word_mask
        offset = offset + 64
    end while

    let mut digest = new_u8(20, 0 as u8)
    index = 0
    while index < 5 do
        let word = state[index]
        digest[index * 4] = ((word >> 24) & 255) as u8
        digest[index * 4 + 1] = ((word >> 16) & 255) as u8
        digest[index * 4 + 2] = ((word >> 8) & 255) as u8
        digest[index * 4 + 3] = (word & 255) as u8
        index = index + 1
    end while
    return nil.std.security::encode_base64_bytes(digest)
end fn
