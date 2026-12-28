@pragma once
module nilweb.mail.mime

import nil.std.core
import nil.std.collections
import nil.std.datetime
import nil.std.net.idna
import nil.std.security.base64
import nil.std.text

const crlf: text = "\r\n"
const months: array<text> = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
const weekdays: array<text> = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
const invalid_message: text = "Invalid or unsupported email message"
const mail_limit: i64 = 1048576
const header_limit: i64 = 65536
const content_limit: i64 = 65536

fn field_is_safe(value: text) -> bool
    let mut index: i64 = 0
    while index < value.len() do
        let code = nil.std.text::byte_at(value, index)
        if code < 32 or code == 127 then return false end if
        index = index + 1
    end while
    return true
end fn

pub struct MailMessage
    sender: text
    subject: text
    content: text
    date: text
    message_id: text
end struct

struct MailField
    name: text
    value: text
end struct

struct MailEntity
    fields: array<MailField>
    content: text
end struct

struct MailParts
    plain: text
    html: text
    count: i64
end struct

fn cut(value: text, maximum: i64) -> text
    if value.len() <= maximum then return value end if
    let mut cutoff = maximum
    while cutoff > 0 and (nil.std.text::byte_at(value, cutoff) & 192) == 128 do
        cutoff = cutoff - 1
    end while
    return value.substr(0, cutoff)
end fn

fn utf8_or_empty(raw: text) -> text
    return nil.std.text::decode_utf8(nil.std.text::to_bytes(raw), false).unwrap_or("")
end fn

fn normalize_lines(raw: text) -> text
    return nil.std.text::replace(nil.std.text::replace(raw, crlf, "\n"), "\r", "\n")
end fn

fn read_entity(raw: text, headers_only: bool) -> Result<MailEntity, text>
    let marker = nil.std.text::index_of(raw, "\n\n")
    if marker < 0 and not headers_only then return Result.Error(invalid_message) end if
    let width = if marker < 0 then raw.len() else marker
    if width > header_limit then return Result.Error(invalid_message) end if
    let lines = nil.std.text::split(raw.substr(0, width), "\n")
    if lines.length() > 512 then return Result.Error(invalid_message) end if
    let mut fields: array<MailField> = []
    let mut index: i32 = 0
    while index < lines.length() do
        let line = lines.get(index).unwrap_or("")
        index = index + 1
        if line == "" then continue end if
        let first = nil.std.text::byte_at(line, 0)
        if first == 32 or first == 9 then
            if fields.len() == 0 then return Result.Error(invalid_message) end if
            let slot = fields.len() - 1
            let previous = fields[slot]
            fields[slot] = MailField { name: previous.name, value: previous.value + " " + nil.std.text::trim(line) }
            continue
        end if
        let colon = nil.std.text::index_of(line, ":")
        if colon <= 0 then return Result.Error(invalid_message) end if
        let name = nil.std.text::to_lower(line.substr(0, colon))
        if not matches(name, "[!-9;-~]{1,127}") then return Result.Error(invalid_message) end if
        fields.push(MailField { name: name, value: nil.std.text::trim(line.substr(colon + 1, line.len() - colon - 1)) })
    end while
    let content = if marker < 0 or headers_only then "" else raw.substr(marker + 2, raw.len() - marker - 2)
    return Result.Ok(MailEntity { fields: fields, content: content })
end fn

fn field(entity: MailEntity, name: text) -> text
    let mut index: i64 = 0
    while index < entity.fields.len() do
        let entry = entity.fields[index]
        if entry.name == name then return entry.value end if
        index = index + 1
    end while
    return ""
end fn

fn hex_value(value: i64) -> i64
    if value >= 48 and value <= 57 then return value - 48 end if
    if value >= 65 and value <= 70 then return value - 55 end if
    if value >= 97 and value <= 102 then return value - 87 end if
    return -1
end fn

fn decode_quoted(value: text, header: bool) -> text
    let mut bytes = new_u8(value.len(), 0 as u8)
    let mut offset: i64 = 0
    let mut size: i64 = 0
    while offset < value.len() do
        let mut code = nil.std.text::byte_at(value, offset)
        if code == 95 and header then code = 32 end if
        if code == 61 and offset + 1 < value.len() then
            if nil.std.text::byte_at(value, offset + 1) == 10 and not header then
                offset = offset + 2
                continue
            end if
            if offset + 2 < value.len() then
                let first = hex_value(nil.std.text::byte_at(value, offset + 1))
                let second = hex_value(nil.std.text::byte_at(value, offset + 2))
                if first >= 0 and second >= 0 then
                    code = first * 16 + second
                    offset = offset + 2
                end if
            end if
        end if
        bytes[size] = code as u8
        size = size + 1
        offset = offset + 1
    end while
    return nil.std.text::from_bytes(bytes).substr(0, size)
end fn

fn decode_base64(value: text) -> Result<text, text>
    let mut compact = nil.std.text::replace(nil.std.text::replace(value, "\n", ""), "\r", "")
    compact = nil.std.text::replace(nil.std.text::replace(compact, " ", ""), "\t", "")
    let remainder = compact.len() % 4
    if remainder == 2 then compact = compact + "==" end if
    if remainder == 3 then compact = compact + "=" end if
    let decoded = nil.std.security::decode_base64_bytes(compact)
    if decoded.is_error() then return Result.Error(invalid_message) end if
    return Result.Ok(nil.std.text::from_bytes(decoded.unwrap()))
end fn

fn decode_charset(raw: text, charset: text) -> Result<text, text>
    let encoding = nil.std.text::to_lower(charset)
    if encoding == "utf-8" or encoding == "utf8" or encoding == "" or encoding == "us-ascii" or encoding == "ascii" then
        return nil.std.text::decode_utf8(nil.std.text::to_bytes(raw), false)
    end if
    let windows = encoding == "windows-1252" or encoding == "cp1252"
    if not windows and encoding != "iso-8859-1" and encoding != "latin1" and encoding != "latin-1" then
        return Result.Error(invalid_message)
    end if
    let codepage = [8364, 65533, 8218, 402, 8222, 8230, 8224, 8225, 710, 8240, 352, 8249, 338, 65533, 381, 65533,
        65533, 8216, 8217, 8220, 8221, 8226, 8211, 8212, 732, 8482, 353, 8250, 339, 65533, 382, 376]
    let mut decoded: text = ""
    let mut offset: i64 = 0
    while offset < raw.len() do
        let mut code = nil.std.text::byte_at(raw, offset)
        if code == 0 then return Result.Error(invalid_message) end if
        if windows and code >= 128 and code <= 159 then code = codepage[code - 128] as i64 end if
        decoded = decoded + Convert.i32_to_char(code as i32)
        offset = offset + 1
    end while
    return Result.Ok(decoded)
end fn

# RFC 2047 permits adjacent encoded words to be separated by folding
# whitespace. Keep intervening literal text and decode known character sets.
pub fn read_mail_header(value: text) -> text
    let mut remaining = cut(value, header_limit)
    let mut result: text = ""
    let mut previous_encoded = false
    while remaining != "" do
        let start = nil.std.text::index_of(remaining, "=?")
        if start < 0 then return cut(result + utf8_or_empty(remaining), 8192) end if
        let literal = utf8_or_empty(remaining.substr(0, start))
        remaining = remaining.substr(start + 2, remaining.len() - start - 2)
        let separator = nil.std.text::index_of(remaining, "?")
        if separator < 1 or separator > 40 or separator + 3 >= remaining.len() or remaining.substr(separator + 2, 1) != "?" then
            result = result + literal + "=?"
            previous_encoded = false
            continue
        end if
        let charset = remaining.substr(0, separator)
        let coding = nil.std.text::to_lower(remaining.substr(separator + 1, 1))
        let suffix = remaining.substr(separator + 3, remaining.len() - separator - 3)
        let closing = nil.std.text::index_of(suffix, "?=")
        if closing < 0 or closing > 256 or (coding != "b" and coding != "q") then
            result = result + literal + "=?"
            previous_encoded = false
            continue
        end if
        let body = suffix.substr(0, closing)
        let decoded: Result<text, text> = if coding == "b" then decode_base64(body) else Result.Ok(decode_quoted(body, true))
        let word: Result<text, text> = if decoded.is_error() then Result.Error(invalid_message) else decode_charset(decoded.unwrap(), charset)
        let consumed = separator + 3 + closing + 2
        if word.is_ok() and field_is_safe(word.unwrap()) then
            if not previous_encoded or nil.std.text::trim(literal) != "" then result = result + literal end if
            result = result + word.unwrap()
            previous_encoded = true
        else
            result = result + literal + "=?" + utf8_or_empty(remaining.substr(0, consumed))
            previous_encoded = false
        end if
        remaining = remaining.substr(consumed, remaining.len() - consumed)
        if result.len() >= 8192 then return cut(result, 8192) end if
    end while
    return result
end fn

fn first_piece(value: text, delimiter: text) -> text
    let index = nil.std.text::index_of(value, delimiter)
    if index < 0 then return value end if
    return value.substr(0, index)
end fn

fn parameter(value: text, name: text) -> text
    let mut index = nil.std.text::index_of(value, ";")
    while index >= 0 and index + 1 < value.len() do
        let part = nil.std.text::trim_start(value.substr(index + 1, value.len() - index - 1))
        let equals = nil.std.text::index_of(part, "=")
        if equals < 0 then return "" end if
        let key = nil.std.text::to_lower(nil.std.text::trim(part.substr(0, equals)))
        let rest = nil.std.text::trim_start(part.substr(equals + 1, part.len() - equals - 1))
        if rest.len() > 0 and nil.std.text::byte_at(rest, 0) == 34 then
            let mut cursor: i64 = 1
            while cursor < rest.len() do
                let octet = nil.std.text::byte_at(rest, cursor)
                if octet == 34 then break end if
                if octet == 92 then cursor = cursor + 1 end if
                cursor = cursor + 1
            end while
            if cursor >= rest.len() then return "" end if
            if key == name then return rest.substr(1, cursor - 1) end if
            index = value.len() - rest.len() + cursor + 1
        else
            if key == name then return nil.std.text::trim(first_piece(rest, ";")) end if
            index = value.len() - rest.len()
        end if
        let next = nil.std.text::index_of(value.substr(index, value.len() - index), ";")
        if next < 0 then return "" end if
        index = index + next
    end while
    return ""
end fn

fn tidy_body(value: text) -> text
    return cut(normalize_lines(value), content_limit)
end fn

fn append_body(left: text, right: text) -> text
    if left == "" then return right end if
    if right == "" then return left end if
    return cut(left + "\n" + right, content_limit)
end fn

fn forwarded_address(raw: text) -> text
    let decoded = read_mail_header(raw)
    let opened = nil.std.text::index_of(decoded, "<")
    if opened < 1 or not nil.std.text::ends_with(decoded, ">") then return decoded end if
    let label = nil.std.text::trim(decoded.substr(0, opened))
    let bare = decoded.substr(opened + 1, decoded.len() - opened - 2)
    if label == "" or not mail_utf8_address(bare) then return decoded end if
    if nil.std.text::starts_with(label, "\"") then return label + " <" + bare + ">" end if
    return "\"" + nil.std.text::replace(label, "\"", "\\\"") + "\" <" + bare + ">"
end fn

fn forwarded_headers(entity: MailEntity) -> text
    let headings: array<text> = ["From", "Subject", "Date", "To", "Cc", "Bcc"]
    let mut result = ""
    let mut slot: i64 = 0
    while slot < headings.len() do
        let label = headings[slot]
        let raw = field(entity, nil.std.text::to_lower(label))
        let mut visible = ""
        if raw != "" then
            if label == "Subject" then
                visible = read_mail_header(raw)
            else if label == "Date" then
                let stamp = nil.std.datetime::parse_iso8601_timestamp(read_mail_date(raw))
                if stamp.is_ok() then
                    let date = write_date(stamp.unwrap()).unwrap_or("")
                    if date.len() > 6 then visible = date.substr(0, date.len() - 5) + "GMT" end if
                end if
            else
                visible = forwarded_address(raw)
            end if
        end if
        if visible != "" then result = result + label + ": " + visible + "\n" end if
        slot = slot + 1
    end while
    return result
end fn

fn safe_html_text(raw: text) -> text
    let escaped = nil.std.text::replace(nil.std.text::replace(nil.std.text::replace(raw, "&", "&amp;"), "<", "&lt;"), ">", "&gt;")
    return nil.std.text::replace(escaped, "\n", "<br>")
end fn

fn extract_text(entity: MailEntity, depth: i64, budget: i64) -> MailParts
    let mut result = MailParts { plain: "", html: "", count: 1 }
    if depth > 10 or budget <= 0 then return result end if
    let disposition = field(entity, "content-disposition")
    let specification = field(entity, "content-type")
    if nil.std.text::to_lower(nil.std.text::trim(first_piece(disposition, ";"))) == "attachment" or
        parameter(disposition, "filename") != "" or parameter(specification, "name") != "" then return result end if
    let kind = nil.std.text::to_lower(nil.std.text::trim(first_piece(specification, ";")))
    if nil.std.text::starts_with(kind, "multipart/") then
        let boundary = parameter(specification, "boundary")
        if boundary == "" or boundary.len() > 70 or not field_is_safe(boundary) then return result end if
        let wire = "\n" + entity.content
        let marker = "\n--" + boundary
        let mut offset: i64 = 0
        let mut opened: i64 = -1
        while offset < wire.len() and result.count < budget do
            let found = nil.std.text::index_of(wire.substr(offset, wire.len() - offset), marker)
            if found < 0 then break end if
            let start = offset + found
            let suffix = start + marker.len()
            let ending = nil.std.text::index_of(wire.substr(suffix, wire.len() - suffix), "\n")
            let tail_length = if ending < 0 then wire.len() - suffix else ending
            let tail = nil.std.text::trim(wire.substr(suffix, tail_length))
            offset = suffix + tail_length + 1
            if tail != "" and tail != "--" then continue end if
            if opened >= 0 and start >= opened then
                let part = read_entity(wire.substr(opened, start - opened), false)
                if part.is_ok() then
                    let child = extract_text(part.unwrap(), depth + 1, budget - result.count)
                    result.count = result.count + child.count
                    if kind == "multipart/alternative" then
                        if child.plain != "" then result.plain = child.plain end if
                        if child.html != "" then result.html = child.html end if
                    else
                        result.plain = append_body(result.plain, child.plain)
                        result.html = append_body(result.html, child.html)
                    end if
                end if
            end if
            if tail == "--" then break end if
            opened = offset
        end while
        return result
    end if
    let transfer = nil.std.text::to_lower(field(entity, "content-transfer-encoding"))
    if kind == "message/rfc822" then
        # Encapsulated octets declared as an attachment or a transfer-coded
        # entity stay attached, matching the text-only mail reader.
        if transfer != "" and transfer != "7bit" and transfer != "8bit" and transfer != "binary" then return result end if
        let nested = read_entity(entity.content, false)
        if nested.is_error() or budget <= 1 or depth >= 10 then return result end if
        let message = nested.unwrap()
        let child = extract_text(message, depth + 1, budget - 1)
        result.count = result.count + child.count
        let headings = forwarded_headers(message)
        if child.plain != "" then
            result.plain = cut((if headings == "" then "" else "\n" + headings + "\n") + child.plain, content_limit)
        end if
        if child.html != "" then
            result.html = cut((if headings == "" then "" else "<br>" + safe_html_text(headings) + "<br>") + child.html, content_limit)
        end if
        return result
    end if
    if kind != "" and kind != "text/plain" and kind != "text/html" then return result end if
    let mut raw = entity.content
    if transfer == "base64" then
        let decoded = decode_base64(raw)
        if decoded.is_error() then return result end if
        raw = decoded.unwrap()
    else if transfer == "quoted-printable" then
        raw = decode_quoted(raw, false)
    else if transfer != "" and transfer != "7bit" and transfer != "8bit" and transfer != "binary" then
        return result
    end if
    let visible = decode_charset(raw, parameter(specification, "charset")).unwrap_or("")
    if kind == "text/html" then result.html = tidy_body(visible) else result.plain = tidy_body(visible) end if
    return result
end fn

fn entity_character(spelling: text) -> text
    if spelling == "amp" then return "&" end if
    if spelling == "lt" then return "<" end if
    if spelling == "gt" then return ">" end if
    if spelling == "quot" then return "\"" end if
    if spelling == "apos" or spelling == "#39" then return "'" end if
    if spelling == "nbsp" then return " " end if
    if not nil.std.text::starts_with(spelling, "#") then return "" end if
    let mut index: i64 = 1
    let mut radix: i64 = 10
    if nil.std.text::starts_with(spelling, "#x") or nil.std.text::starts_with(spelling, "#X") then
        index = 2
        radix = 16
    end if
    let mut point: i64 = 0
    while index < spelling.len() do
        let digit = hex_value(nil.std.text::byte_at(spelling, index))
        if digit < 0 or digit >= radix then return "" end if
        point = point * radix + digit
        if point > 1114111 then return "" end if
        index = index + 1
    end while
    if point < 32 or (point >= 127 and point <= 159) or (point >= 55296 and point <= 57343) then return "" end if
    return Convert.i32_to_char(point as i32)
end fn

# Convert HTML mail to text without evaluating markup, styles or links.
pub fn mail_html_text(html: text) -> text
    let material = cut(html, content_limit)
    let mut output: text = ""
    let mut offset: i64 = 0
    let mut hidden: text = ""
    while offset < material.len() and output.len() < content_limit do
        let octet = nil.std.text::byte_at(material, offset)
        if octet == 60 then
            let rest = material.substr(offset + 1, material.len() - offset - 1)
            if nil.std.text::starts_with(rest, "!--") then
                let finish = nil.std.text::index_of(rest, "-->")
                if finish < 0 then break end if
                offset = offset + finish + 4
                continue
            end if
            let finish = nil.std.text::index_of(rest, ">")
            if finish >= 0 and finish <= 2048 then
                let full = nil.std.text::to_lower(nil.std.text::trim(rest.substr(0, finish)))
                let name = first_piece(first_piece(first_piece(full, " "), "\n"), "\t")
                if hidden != "" then
                    if name == "/" + hidden then hidden = "" end if
                else if name == "style" or name == "script" then
                    hidden = name
                else if name == "br" or name == "br/" or name == "/p" or name == "/div" or name == "/li" or name == "/tr" then
                    output = output + "\n"
                end if
                offset = offset + finish + 2
                continue
            end if
        end if
        if hidden == "" then
            if octet == 38 then
                let width = if material.len() - offset - 1 > 16 then 16 else material.len() - offset - 1
                let nearby = material.substr(offset + 1, width)
                let finish = nil.std.text::index_of(nearby, ";")
                if finish >= 0 then
                    let decoded = entity_character(nearby.substr(0, finish))
                    if decoded != "" then
                        output = output + decoded
                        offset = offset + finish + 2
                        continue
                    end if
                end if
            end if
            output = output + material.substr(offset, 1)
        end if
        offset = offset + 1
    end while
    return nil.std.text::trim(cut(output, content_limit))
end fn

fn read_sender(from: text) -> text
    let source = cut(from, 4096)
    let mut cursor: i64 = 0
    let mut sender: text = ""
    let mut count: i64 = 0
    while cursor < source.len() and count < 20 do
        let remaining = source.substr(cursor, source.len() - cursor)
        let opened = nil.std.text::index_of(remaining, "<")
        if opened < 0 then break end if
        let tail = remaining.substr(opened + 1, remaining.len() - opened - 1)
        let closed = nil.std.text::index_of(tail, ">")
        if closed < 0 then break end if
        let address = nil.std.text::trim(tail.substr(0, closed))
        if mail_utf8_address(address) then
            if sender != "" then sender = sender + ", " end if
            sender = sender + address
            count = count + 1
        end if
        cursor = cursor + opened + closed + 2
    end while
    if sender != "" then return sender end if
    let bare = mail_utf8_recipients(nil.std.text::trim(source))
    if bare.is_error() then return "" end if
    let addresses = bare.unwrap()
    let mut index: i64 = 0
    while index < addresses.len() do
        if index != 0 then sender = sender + ", " end if
        sender = sender + addresses[index]
        index = index + 1
    end while
    return sender
end fn

pub fn read_mail_date(value: text) -> text
    let original = nil.std.text::trim(cut(value, 128))
    let iso = nil.std.datetime::parse_iso8601_timestamp(original)
    if iso.is_ok() then return nil.std.datetime::format_utc_iso8601(iso.unwrap()).unwrap_or("") end if
    let comma = nil.std.text::index_of(original, ",")
    let words = nil.std.text::split_whitespace(original.substr(comma + 1, original.len() - comma - 1))
    if words.length() < 5 then return "" end if
    let day_text = words.get(0).unwrap_or("")
    let month_text = nil.std.text::to_lower(words.get(1).unwrap_or(""))
    let year_text = words.get(2).unwrap_or("")
    let mut time = words.get(3).unwrap_or("")
    let mut zone = nil.std.text::to_lower(words.get(4).unwrap_or(""))
    if not matches(day_text, "[0-9]{1,2}") or not matches(year_text, "[0-9][0-9]|[0-9][0-9][0-9][0-9]") then return "" end if
    let mut day = day_text
    if day.len() == 1 then day = "0" + day end if
    let mut year = year_text
    if year.len() == 2 then
        year = (if Convert.try_to_i64(year).unwrap_or(0) < 50 then "20" else "19") + year
    end if
    let mut month: i64 = 1
    while month <= 12 and month_text != nil.std.text::to_lower(months[month - 1]) do
        month = month + 1
    end while
    if month > 12 then return "" end if
    if time.len() == 5 then time = time + ":00" end if
    if zone == "gmt" or zone == "ut" or zone == "utc" or zone == "z" then zone = "+0000" end if
    if not matches(zone, "[+-][0-9][0-9][0-9][0-9]") then return "" end if
    let formatted = year + "-" + two_digit(month) + "-" + day + "T" + time + zone.substr(0, 3) + ":" + zone.substr(3, 2)
    let instant = nil.std.datetime::parse_iso8601_timestamp(formatted)
    if instant.is_error() then return "" end if
    return nil.std.datetime::format_utc_iso8601(instant.unwrap()).unwrap_or("")
end fn

# Parse bounded text, ordinary multipart, and inline unencoded forwarded
# messages. Named and transfer-encoded attachments stay outside the text.
pub fn read_mail_message(raw: text, headers_only: bool) -> Result<MailMessage, text>
    if raw.len() > mail_limit or (headers_only and raw.len() > header_limit) then return Result.Error(invalid_message) end if
    let entity = read_entity(normalize_lines(raw), headers_only)
    if entity.is_error() then return Result.Error(invalid_message) end if
    let saved = entity.unwrap()
    let mut content: text = ""
    if not headers_only then
        let body = extract_text(saved, 0, 100)
        if body.plain != "" then
            content = body.plain
        else
            content = mail_html_text(body.html)
        end if
    end if
    let identity = field(saved, "message-id")
    let message_id = if mail_message_id(identity) then identity else ""
    return Result.Ok(MailMessage {
        sender: read_sender(field(saved, "from")),
        subject: read_mail_header(field(saved, "subject")),
        content: content,
        date: read_mail_date(field(saved, "date")),
        message_id: message_id
    })
end fn

fn matches(value: text, grammar: text) -> bool
    let pattern = nil.std.text::compile_pattern(grammar)
    if pattern.is_error() then return false end if
    return nil.std.text::full_match(pattern.unwrap(), value).unwrap_or(Option.None).is_some()
end fn

# SMTPUTF8 addresses need separate capability negotiation. The text writer
# accepts the ASCII envelope form, including internationalized domain A-labels.
pub fn mail_address(value: text) -> bool
    if value.len() < 3 or value.len() > 320 then return false end if
    let parts = nil.std.text::split(value, "@")
    if parts.length() != 2 then return false end if
    let local = parts.get(0).unwrap_or("")
    let domain = parts.get(1).unwrap_or("")
    if local.len() > 64 or domain.len() > 253 or not matches(local, "[A-Za-z0-9!#$%&'*+/=?^_`{|}~-]+([.][A-Za-z0-9!#$%&'*+/=?^_`{|}~-]+)*") then
        return false
    end if
    let labels = nil.std.text::split(domain, ".")
    if labels.length() < 2 then return false end if
    let mut index: i32 = 0
    while index < labels.length() do
        if not matches(labels.get(index).unwrap_or(""), "[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?") then return false end if
        index = index + 1
    end while
    return true
end fn

pub fn mail_address_uses_utf8(value: text) -> bool
    let mut slot: i64 = 0
    while slot < value.len() do
        if nil.std.text::byte_at(value, slot) >= 128 then return true end if
        slot = slot + 1
    end while
    return false
end fn

# RFC 6531 keeps the dot-atom syntax for UTF-8 local parts. ASCII domain
# spelling is preserved. A raw Unicode domain becomes an A-label domain for
# an ASCII local part and a normalized U-label domain when SMTPUTF8 is needed.
pub fn normalize_mail_utf8_address(value: text) -> Result<text, text>
    let invalid = "Invalid email address."
    if not mail_address_uses_utf8(value) then
        if mail_address(value) then return Result.Ok(value) end if
        return Result.Error(invalid)
    end if
    if value.len() > 320 or not field_is_safe(value) or not nil.std.text::is_valid_utf8(nil.std.text::to_bytes(value), false) then
        return Result.Error(invalid)
    end if
    let parts = nil.std.text::split(value, "@")
    if parts.length() != 2 then return Result.Error(invalid) end if
    let local = parts.get(0).unwrap_or("")
    let domain = parts.get(1).unwrap_or("")
    if local.len() > 64 or nil.std.text::trim(local) != local or nil.std.text::split_whitespace(local).length() != 1 then return Result.Error(invalid) end if
    let mut ascii_shape = ""
    let mut slot: i64 = 0
    while slot < local.len() do
        let byte = nil.std.text::byte_at(local, slot)
        if byte < 128 then
            ascii_shape = ascii_shape + local.substr(slot, 1)
        else if byte >= 192 then
            ascii_shape = ascii_shape + "x"
        end if
        slot = slot + 1
    end while
    let convert = mail_address_uses_utf8(domain)
    let ascii_domain = if convert then nil.std.net::idna_to_ascii(domain) else Result.Ok(domain)
    if ascii_domain.is_error() then return Result.Error(ascii_domain.unwrap_error()) end if
    if not mail_address(ascii_shape + "@" + ascii_domain.unwrap()) then return Result.Error(invalid) end if
    if convert and mail_address_uses_utf8(local) then
        let canonical = nil.std.net::idna_to_unicode(ascii_domain.unwrap())
        if canonical.is_error() then return canonical end if
        return Result.Ok(local + "@" + canonical.unwrap())
    end if
    return Result.Ok(local + "@" + ascii_domain.unwrap())
end fn

pub fn mail_utf8_address(value: text) -> bool
    return normalize_mail_utf8_address(value).is_ok()
end fn

fn checked_recipients(value: text, allow_utf8: bool) -> Result<array<text>, text>
    let error = "Enter up to 20 email addresses separated by commas."
    if value.len() > 6656 or not field_is_safe(value) then return Result.Error(error) end if
    let parts = nil.std.text::split(value, ",")
    if parts.length() < 1 or parts.length() > 20 then return Result.Error(error) end if
    let mut addresses: array<text> = []
    let mut index: i32 = 0
    while index < parts.length() do
        let address = nil.std.text::trim(parts.get(index).unwrap_or(""))
        if allow_utf8 then
            let checked = normalize_mail_utf8_address(address)
            if checked.is_error() then return Result.Error(checked.unwrap_error()) end if
            addresses.push(checked.unwrap())
        else
            if not mail_address(address) then return Result.Error(error) end if
            addresses.push(address)
        end if
        index = index + 1
    end while
    return Result.Ok(addresses)
end fn

pub fn mail_recipients(value: text) -> Result<array<text>, text>
    return checked_recipients(value, false)
end fn

pub fn mail_utf8_recipients(value: text) -> Result<array<text>, text>
    return checked_recipients(value, true)
end fn

pub fn mail_message_id(value: text) -> bool
    return value.len() <= 986 and matches(value, "<[!-;=?-~]+@[!-;=?-~]+>") and
        nil.std.text::split(value, "@").length() == 2
end fn

fn two_digit(value: i64) -> text
    if value < 10 then return "0" + Convert.i64_to_text(value) end if
    return Convert.i64_to_text(value)
end fn

fn write_date(stamp: i64) -> Result<text, text>
    let clock = nil.std.datetime::calendar_fields(stamp, false)
    if clock.is_error() then return Result.Error(invalid_message) end if
    let fields = clock.unwrap()
    return Result.Ok(weekdays[fields.weekday] + ", " + two_digit(fields.day) + " " +
        months[fields.month - 1] + " " + Convert.i64_to_text(fields.year) + " " +
        two_digit(fields.hour) + ":" + two_digit(fields.minute) + ":" + two_digit(fields.second) + " +0000")
end fn

fn write_subject(value: text) -> Result<text, text>
    if matches(value, "[ -~]{0,69}") then return Result.Ok(value) end if
    let mut result: text = ""
    let mut offset: i64 = 0
    while offset < value.len() do
        let mut cutoff = offset + 42
        if cutoff > value.len() then cutoff = value.len() end if
        while cutoff < value.len() and (nil.std.text::byte_at(value, cutoff) & 192) == 128 do
            cutoff = cutoff - 1
        end while
        let encoded = nil.std.security::encode_base64_bytes(nil.std.text::to_bytes(value.substr(offset, cutoff - offset)))
        if encoded.is_error() then return Result.Error(invalid_message) end if
        if offset != 0 then result = result + crlf + " " end if
        result = result + "=?UTF-8?B?" + encoded.unwrap() + "?="
        offset = cutoff
    end while
    return Result.Ok(result)
end fn

# Compose a text-only RFC 5322 message. The caller owns transport, SMTP
# transparency, authentication and the provenance of any reply reference.
pub fn write_text_mail(sender: text, recipients: array<text>, subject: text, content: text, message_id: text,
                       reply_id: text, references: array<text>, stamp: i64) -> Result<text, text>
    return write_mail(sender, recipients, subject, content, message_id, reply_id, references, stamp, false)
end fn

# The transport must require SMTPUTF8 before sending this form to an SMTP peer.
pub fn write_utf8_text_mail(sender: text, recipients: array<text>, subject: text, content: text, message_id: text,
                            reply_id: text, references: array<text>, stamp: i64) -> Result<text, text>
    return write_mail(sender, recipients, subject, content, message_id, reply_id, references, stamp, true)
end fn

fn write_mail(sender: text, recipients: array<text>, subject: text, content: text, message_id: text,
              reply_id: text, references: array<text>, stamp: i64, allow_utf8: bool) -> Result<text, text>
    let sender_address = if allow_utf8 then normalize_mail_utf8_address(sender)
        else if mail_address(sender) then Result.Ok(sender) else Result.Error(invalid_message)
    if sender_address.is_error() or recipients.len() < 1 or recipients.len() > 20 or
        subject.len() > 998 or not field_is_safe(subject) or
        not nil.std.text::is_valid_utf8(nil.std.text::to_bytes(subject), false) or
        content.len() > content_limit or nil.std.text::trim(content) == "" or
        not nil.std.text::is_valid_utf8(nil.std.text::to_bytes(content), false) or
        not mail_message_id(message_id) or references.len() > 20 or (reply_id != "" and not mail_message_id(reply_id)) then
        return Result.Error(invalid_message)
    end if
    let date = write_date(stamp)
    let encoded_subject = write_subject(subject)
    if date.is_error() or encoded_subject.is_error() then return Result.Error(invalid_message) end if
    let mut result = "From: " + sender_address.unwrap() + crlf + "To: "
    let mut index: i64 = 0
    while index < recipients.len() do
        let address = recipients[index]
        let clean = if allow_utf8 then normalize_mail_utf8_address(address)
            else if mail_address(address) then Result.Ok(address) else Result.Error(invalid_message)
        if clean.is_error() then return Result.Error(invalid_message) end if
        if index != 0 then result = result + "," + crlf + " " end if
        result = result + clean.unwrap()
        index = index + 1
    end while
    result = result + crlf + "Subject: " + encoded_subject.unwrap() + crlf + "Date: " + date.unwrap() +
        crlf + "Message-ID: " + message_id + crlf
    if reply_id != "" then result = result + "In-Reply-To: " + reply_id + crlf end if
    if references.len() > 0 then
        result = result + "References:"
        index = 0
        while index < references.len() do
            if not mail_message_id(references[index]) then return Result.Error(invalid_message) end if
            result = result + crlf + " " + references[index]
            index = index + 1
        end while
        result = result + crlf
    end if
    let bare_lines = nil.std.text::replace(nil.std.text::replace(content, crlf, "\n"), "\r", "\n")
    let encoded = nil.std.security::encode_base64_bytes(nil.std.text::to_bytes(nil.std.text::replace(bare_lines, "\n", crlf)))
    if encoded.is_error() then return Result.Error(invalid_message) end if
    let body = encoded.unwrap()
    result = result + "MIME-Version: 1.0" + crlf + "Content-Type: text/plain; charset=UTF-8" + crlf +
        "Content-Transfer-Encoding: base64" + crlf + crlf
    let mut offset: i64 = 0
    while offset < body.len() do
        let mut width: i64 = 76
        if body.len() - offset < width then width = body.len() - offset end if
        result = result + body.substr(offset, width) + crlf
        offset = offset + width
    end while
    return Result.Ok(result)
end fn
