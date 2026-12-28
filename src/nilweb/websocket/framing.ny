@pragma once
module nilweb.websocket.framing

import nil.std.core
import nil.std.collections
import nil.std.text
import nil.std.security.random

pub struct WebSocketFrame
    pub final: bool
    pub opcode: i64
    pub data: text
    pub next: i64
end struct

const maximum_frame: i64 = 16777216 as i64

fn known_opcode(opcode: i64) -> bool
    return opcode == 0 or opcode == 1 or opcode == 2 or opcode == 8 or opcode == 9 or opcode == 10
end fn

fn check_frame(final: bool, opcode: i64, length: i64) -> Result<bool, text>
    if not known_opcode(opcode) then return Result.Error("Unknown WebSocket opcode") end if
    if opcode >= 8 and (not final or length > 125 or (opcode == 8 and length == 1)) then
        return Result.Error("Invalid WebSocket control frame")
    end if
    return Result.Ok(true)
end fn

# Decode one unmasked frame received from a server. None means more bytes are
# needed without advancing the caller's cursor. Message fragmentation and
# text validation are handled after frame decoding by the connection.
pub fn server_frame(data: text, offset: i64, limit: i64) -> Result<Option<WebSocketFrame>, text>
    let size = data.len() as i64
    if offset < 0 or offset > size or limit < 0 or limit > maximum_frame then
        return Result.Error("Invalid WebSocket frame window")
    end if
    if size - offset < 2 then return Result.Ok(Option.None) end if
    let flags = nil.std.text::byte_at(data, offset)
    let indicator = nil.std.text::byte_at(data, offset + 1)
    if (flags & 112) != 0 then return Result.Error("Unexpected WebSocket extension bits") end if
    if (indicator & 128) != 0 then return Result.Error("Server WebSocket frame must be unmasked") end if
    let final = (flags & 128) != 0
    let opcode = flags & 15
    let marker = indicator & 127
    let checked = check_frame(final, opcode, marker)
    if checked.is_error() then return Result.Error(checked.unwrap_error()) end if
    let extra: i64 = if marker == 126 then 2 else if marker == 127 then 8 else 0 end if end if
    let payload = offset + 2 + extra
    if size < payload then return Result.Ok(Option.None) end if
    let mut length = marker
    if extra > 0 then
        length = 0
        let mut index = offset + 2
        while index < payload do
            let byte = nil.std.text::byte_at(data, index)
            if length > (limit - byte) / 256 then return Result.Error("WebSocket frame exceeds its payload limit") end if
            length = length * 256 + byte
            index = index + 1
        end while
        if length < 126 or (extra == 8 and length < 65536) then
            return Result.Error("WebSocket extended length is not minimally encoded")
        end if
    end if
    if length > limit then return Result.Error("WebSocket frame exceeds its payload limit") end if
    if size - payload < length then return Result.Ok(Option.None) end if
    let bytes = nil.std.text::substring(data, payload, length)
    return Result.Ok(Option.Some(WebSocketFrame { final: final, opcode: opcode, data: bytes, next: payload + length }))
end fn

# Serialize a client frame using a fresh independent unpredictable mask.
pub fn client_frame(final: bool, opcode: i64, data: array<u8>) -> Result<array<u8>, text>
    let length = data.len() as i64
    if length > maximum_frame then return Result.Error("WebSocket frame exceeds its payload limit") end if
    let checked = check_frame(final, opcode, length)
    if checked.is_error() then return Result.Error(checked.unwrap_error()) end if
    let random = nil.std.security::random_bytes(4)
    if random.is_error() then return Result.Error(random.unwrap_error()) end if
    let mask = nil.std.text::to_bytes(random.unwrap())
    let extra: i32 = if length < 126 then 0 else if length < 65536 then 2 else 8 end if end if
    let marker = if extra == 0 then length else if extra == 2 then 126 else 127 end if end if
    let offset = 2 + extra
    let data_start = offset + 4
    let mut header = new_u8(data_start, 0 as u8)
    header[0] = (if final then opcode + 128 else opcode end if) as u8
    header[1] = (marker + 128) as u8
    let mut index: i32 = 0
    while index < extra do
        header[2 + index] = ((length >> (8 * (extra - index - 1))) & 255) as u8
        index = index + 1
    end while
    index = 0
    while index < 4 do
        header[offset + index] = mask[index]
        index = index + 1
    end while
    return xor_repeating_bytes(data, mask, header)
end fn

pub fn valid_text(data: text) -> bool
    return nil.std.text::decode_utf8(nil.std.text::to_bytes(data), true).is_ok()
end fn

pub fn close_payload_valid(data: text) -> bool
    if data.len() == 0 then return true end if
    if data.len() < 2 or data.len() > 125 then return false end if
    let code = nil.std.text::byte_at(data, 0) * 256 + nil.std.text::byte_at(data, 1)
    let valid_code = (code >= 1000 and code <= 1014 and code != 1004 and code != 1005 and code != 1006)
        or (code >= 3000 and code <= 4999)
    return valid_code and valid_text(nil.std.text::substring(data, 2, (data.len() as i64) - 2))
end fn

pub fn mask_frame(opcode: i64, data: text) -> Result<text, text>
    let frame = client_frame(true, opcode, nil.std.text::to_bytes(data))
    if frame.is_error() then return Result.Error(frame.unwrap_error()) end if
    return Result.Ok(nil.std.text::from_bytes(frame.unwrap()))
end fn

pub fn normal_close_payload() -> text
    let bytes: array<u8> = [3 as u8, 232 as u8]
    return nil.std.text::from_bytes(bytes)
end fn
