@pragma once
module nilweb.websocket.handshake

import nil.std.core
import nil.std.collections
import nil.std.text
import nil.std.security.random
import nil.std.security.base64

pub fn new_key() -> Result<text, text>
    let random = nil.std.security::random_bytes(16)
    if random.is_error() then return Result.Error(random.unwrap_error()) end if
    return nil.std.security::encode_base64_bytes(nil.std.text::to_bytes(random.unwrap()))
end fn

fn token(value: text) -> bool
    if value.len() == 0 then return false end if
    let mut offset: i64 = 0
    while offset < value.len() as i64 do
        let byte = nil.std.text::byte_at(value, offset)
        let ascii = (byte >= 48 and byte <= 57) or (byte >= 65 and byte <= 90) or (byte >= 97 and byte <= 122)
        if not ascii and nil.std.text::index_of("!#$%&'*+-.^`|~", nil.std.text::substring(value, offset, 1)) < 0 then
            return false
        end if
        offset = offset + 1
    end while
    return true
end fn

fn field_bytes(value: text) -> bool
    let mut offset: i64 = 0
    while offset < value.len() as i64 do
        let byte = nil.std.text::byte_at(value, offset)
        if (byte < 32 and byte != 9) or byte == 127 then return false end if
        offset = offset + 1
    end while
    return true
end fn

fn trim_ows(value: text) -> text
    let mut start: i64 = 0
    let mut end_at = value.len() as i64
    while start < end_at do
        let byte = nil.std.text::byte_at(value, start)
        if byte != 9 and byte != 32 then break end if
        start = start + 1
    end while
    while end_at > start do
        let byte = nil.std.text::byte_at(value, end_at - 1)
        if byte != 9 and byte != 32 then break end if
        end_at = end_at - 1
    end while
    return nil.std.text::substring(value, start, end_at - start)
end fn

pub fn validate_upgrade(headers: text, expected: text) -> Result<bool, text>
    let lines = nil.std.text::split(headers, "\r\n")
    if lines.length() == 0 then return Result.Error("Missing WebSocket response status") end if
    let status = lines.get(0).unwrap()
    if not nil.std.text::starts_with(status, "HTTP/1.1 101 ") or not field_bytes(status) then
        return Result.Error("WebSocket peer did not switch protocols")
    end if
    if lines.length() > 65 then return Result.Error("Too many WebSocket handshake fields") end if
    let mut accepted = false
    let mut upgrade = false
    let mut connection = false
    let mut index: i32 = 1
    while index < lines.length() do
        let line = lines.get(index).unwrap()
        let colon = nil.std.text::index_of(line, ":")
        if colon < 1 or not field_bytes(line) then return Result.Error("Malformed WebSocket handshake field") end if
        let name = nil.std.text::substring(line, 0, colon)
        if not token(name) then return Result.Error("Malformed WebSocket handshake field name") end if
        let kind = nil.std.text::to_lower(name)
        let value = trim_ows(nil.std.text::substring(line, colon + 1, (line.len() as i64) - colon - 1))
        if kind == "sec-websocket-accept" then
            if accepted or value != expected then return Result.Error("Invalid WebSocket handshake acceptance") end if
            accepted = true
        end if
        if kind == "upgrade" then
            if upgrade or nil.std.text::to_lower(value) != "websocket" then return Result.Error("Invalid WebSocket protocol selection") end if
            upgrade = true
        end if
        if kind == "connection" then
            let tokens = nil.std.text::split(value, ",")
            let mut position: i32 = 0
            while position < tokens.length() do
                let item = trim_ows(tokens.get(position).unwrap())
                if not token(item) then return Result.Error("Invalid WebSocket connection field") end if
                if nil.std.text::to_lower(item) == "upgrade" then connection = true end if
                position = position + 1
            end while
        end if
        if (kind == "sec-websocket-extensions" or kind == "sec-websocket-protocol" or kind == "transfer-encoding" or kind == "content-length") then
            return Result.Error("Unexpected framing or negotiation in WebSocket handshake")
        end if
        index = index + 1
    end while
    if not accepted or not upgrade or not connection then return Result.Error("Incomplete WebSocket upgrade") end if
    return Result.Ok(true)
end fn
