@pragma once
module nilweb.mail.mailbox

import nil.std.core
import nil.std.collections
import nil.std.security.base64
import nil.std.text

const invalid_name: text = "Invalid IMAP mailbox name"
const maximum_bytes: i64 = 4096

# IMAP4rev1 uses a modified UTF-7 spelling for mailbox names. This is
# independent of the MIME charset and content transfer encoding of a message.
pub fn decode_imap_mailbox(wire: text) -> Result<text, text>
    if wire.len() > maximum_bytes then return Result.Error(invalid_name) end if
    let mut name: text = ""
    let mut offset: i64 = 0
    while offset < wire.len() do
        let octet = nil.std.text::byte_at(wire, offset)
        if octet < 32 or octet > 126 then return Result.Error(invalid_name) end if
        if octet != 38 then
            name = name + nil.std.text::from_byte(octet)
            offset = offset + 1
            continue
        end if
        let rest = wire.substr(offset + 1, wire.len() - offset - 1)
        let closing = nil.std.text::index_of(rest, "-")
        if closing < 0 then return Result.Error(invalid_name) end if
        offset = offset + closing + 2
        if closing == 0 then
            name = name + "&"
            continue
        end if
        let mut encoded = rest.substr(0, closing)
        if nil.std.text::contains(encoded, "/") or nil.std.text::contains(encoded, "=") then return Result.Error(invalid_name) end if
        encoded = nil.std.text::replace(encoded, ",", "/")
        if encoded.len() % 4 == 2 then encoded = encoded + "==" end if
        if encoded.len() % 4 == 3 then encoded = encoded + "=" end if
        let decoded = nil.std.security::decode_base64_bytes(encoded)
        if decoded.is_error() then return Result.Error(invalid_name) end if
        let bytes = decoded.unwrap()
        if bytes.len() % 2 != 0 then return Result.Error(invalid_name) end if
        let mut index: i64 = 0
        while index < bytes.len() do
            let mut point = (bytes[index] as i64) * 256 + (bytes[index + 1] as i64)
            index = index + 2
            if point >= 55296 and point <= 56319 then
                if index + 1 >= bytes.len() then return Result.Error(invalid_name) end if
                let tail = (bytes[index] as i64) * 256 + (bytes[index + 1] as i64)
                if tail < 56320 or tail > 57343 then return Result.Error(invalid_name) end if
                point = 65536 + (point - 55296) * 1024 + tail - 56320
                index = index + 2
            else if point < 127 or (point >= 56320 and point <= 57343) then
                return Result.Error(invalid_name)
            end if
            name = name + Convert.i32_to_char(point as i32)
        end while
    end while
    return Result.Ok(name)
end fn

fn encode_run(bytes: array<u8>, count: i64) -> Result<text, text>
    let exact = nil.std.text::to_bytes(nil.std.text::from_bytes(bytes).substr(0, count))
    let encoded = nil.std.security::encode_base64_bytes(exact)
    if encoded.is_error() then return Result.Error(invalid_name) end if
    return Result.Ok("&" + nil.std.text::replace(nil.std.text::trim_chars(encoded.unwrap(), "="), "/", ",") + "-")
end fn

pub fn encode_imap_mailbox(name: text) -> Result<text, text>
    if name.len() > maximum_bytes or not nil.std.text::is_valid_utf8(nil.std.text::to_bytes(name), false) then
        return Result.Error(invalid_name)
    end if
    let mut wire: text = ""
    let mut bytes = new_u8(name.len() * 2, 0 as u8)
    let mut count: i64 = 0
    let mut offset: i64 = 0
    while offset < name.len() do
        let first = nil.std.text::byte_at(name, offset)
        offset = offset + 1
        if first < 32 or first == 127 then return Result.Error(invalid_name) end if
        if first < 127 then
            if count > 0 then
                let run = encode_run(bytes, count)
                if run.is_error() then return Result.Error(invalid_name) end if
                wire = wire + run.unwrap()
                count = 0
            end if
            if first == 38 then wire = wire + "&-" else wire = wire + nil.std.text::from_byte(first) end if
            continue
        end if
        let length = if first < 224 then 2 else if first < 240 then 3 else 4 end if
        let mut point = first & ((1 << (7 - length)) - 1)
        let mut following: i64 = 1
        while following < length do
            point = point * 64 + (nil.std.text::byte_at(name, offset) & 63)
            offset = offset + 1
            following = following + 1
        end while
        if point > 65535 then
            point = point - 65536
            let upper = 55296 + point / 1024
            bytes[count] = (upper / 256) as u8
            bytes[count + 1] = (upper % 256) as u8
            count = count + 2
            point = 56320 + point % 1024
        end if
        bytes[count] = (point / 256) as u8
        bytes[count + 1] = (point % 256) as u8
        count = count + 2
    end while
    if count > 0 then
        let run = encode_run(bytes, count)
        if run.is_error() then return Result.Error(invalid_name) end if
        wire = wire + run.unwrap()
    end if
    if wire.len() > maximum_bytes then return Result.Error(invalid_name) end if
    return Result.Ok(wire)
end fn
