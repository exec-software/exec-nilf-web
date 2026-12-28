module nilweb.tests.websocket_wire

import nil.std.core
import nil.std.collections
import nil.std.text
import nilweb.websocket.challenge
import nilweb.websocket.framing

fn frame_contract() -> bool
    let sample: array<u8> = [81 as u8, 129 as u8, 2 as u8, 72 as u8, 105 as u8, 137 as u8, 0 as u8]
    let first = server_frame(nil.std.text::from_bytes(sample), 1, 512).unwrap().unwrap()
    let second = server_frame(nil.std.text::from_bytes(sample), first.next, 512).unwrap().unwrap()
    if not first.final or first.opcode != 1 or first.data != "Hi" then return false end if
    if not second.final or second.opcode != 9 or second.data.len() != 0 then return false end if
    let short: array<u8> = [129 as u8, 2 as u8, 72 as u8]
    if server_frame(nil.std.text::from_bytes(short), 0, 512).unwrap().is_some() then return false end if
    let masked: array<u8> = [129 as u8, 129 as u8]
    let extension: array<u8> = [193 as u8, 0 as u8]
    let invalid_length: array<u8> = [130 as u8, 126 as u8, 0 as u8, 125 as u8]
    let control: array<u8> = [9 as u8, 1 as u8, 0 as u8]
    let bad_close: array<u8> = [136 as u8, 1 as u8, 0 as u8]
    let huge: array<u8> = [130 as u8, 127 as u8, 128 as u8, 0 as u8, 0 as u8, 0 as u8, 0 as u8, 0 as u8, 0 as u8, 0 as u8]
    return server_frame(nil.std.text::from_bytes(masked), 0, 512).is_error() and server_frame(nil.std.text::from_bytes(extension), 0, 512).is_error()
        and server_frame(nil.std.text::from_bytes(invalid_length), 0, 512).is_error() and server_frame(nil.std.text::from_bytes(control), 0, 512).is_error()
        and server_frame(nil.std.text::from_bytes(bad_close), 0, 512).is_error() and server_frame(nil.std.text::from_bytes(huge), 0, 16777216).is_error()
end fn

fn client_contract() -> bool
    let data = nil.std.text::to_bytes("Mask me")
    let framed = client_frame(true, 1, data).unwrap()
    if framed.len() != 13 or framed[0] != (129 as u8) or framed[1] != (135 as u8) then return false end if
    let mut index = 0
    while index < data.len() do
        if (framed[6 + index] ^ framed[2 + index % 4]) != data[index] then return false end if
        index = index + 1
    end while
    let extended = client_frame(true, 2, new_u8(126, 65 as u8)).unwrap()
    return extended.len() == 134 and extended[1] == (254 as u8) and extended[2] == (0 as u8) and extended[3] == (126 as u8)
        and client_frame(true, 9, new_u8(126, 65 as u8)).is_error()
end fn

fn utf8_contract() -> bool
    let valid: array<u8> = [0 as u8, 194 as u8, 128 as u8, 244 as u8, 143 as u8, 191 as u8, 191 as u8]
    let overlong: array<u8> = [224 as u8, 128 as u8, 128 as u8]
    let surrogate: array<u8> = [237 as u8, 160 as u8, 128 as u8]
    let truncated: array<u8> = [240 as u8, 144 as u8, 128 as u8]
    let above_maximum: array<u8> = [244 as u8, 144 as u8, 128 as u8, 128 as u8]
    let stray_continuation: array<u8> = [128 as u8]
    return valid_text("") and valid_text(nil.std.text::from_bytes(valid))
        and not valid_text(nil.std.text::from_bytes(overlong))
        and not valid_text(nil.std.text::from_bytes(surrogate))
        and not valid_text(nil.std.text::from_bytes(truncated))
        and not valid_text(nil.std.text::from_bytes(above_maximum))
        and not valid_text(nil.std.text::from_bytes(stray_continuation))
end fn

fn main() -> i32
    let challenge = websocket_accept("dGhlIHNhbXBsZSBub25jZQ==").unwrap()
    if challenge != "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=" or not websocket_accept("dGhlIHNhbXBsZSBub25jZR==").is_error() then return 1 end if
    if not frame_contract() then return 2 end if
    if not client_contract() then return 3 end if
    if not utf8_contract() then return 4 end if
    return 0
end fn
