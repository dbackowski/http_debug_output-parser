# frozen_string_literal: true

# Regenerates spec/fixtures/escaped_debug_output.txt.
#
# Wholly invented request/response for a fictional order API -- no captured traffic. Every value is
# either a reserved documentation value (example.com, RFC 5737 IPs) or an obvious placeholder.
#
# What the fixture *does* reproduce is the shape of net/http debug output captured in its escaped
# (inspected) form, which is what Parser#normalize exists to undo. Each property below is load
# bearing; changing one stops exercising a branch of the fix:
#
#   1. CRLFs are literal "\r\n" pairs      -> without unescaping, the request line never splits
#                                             into method/path/headers
#   2. quotes are literal "\""             -> without unescaping, JSON.parse raises
#   3. "<- " markers stand alone           -> the marker must be rejoined with the payload line
#      (with significant trailing space)      that follows it
#   4. blank lines pad every entry         -> they must be dropped before the range scan
#   5. a real tab, escaped to "\t"         -> exercises the tab branch of ESCAPE_SEQUENCES
#   6. "\\" pairs around a literal         -> exercises the escaped-backslash branch, and guards
#      backslash-r ("linePattern")            the single-pass gsub: "\\r" must decode to a literal
#                                             backslash + r, NOT to a carriage return
#   7. two unicode-escape depths           -> "\\u003c" (escaped once more by the capture) and
#      side by side                           "•" (passed through) must both survive to
#                                             JSON.parse
#
# Run with: ruby spec/fixtures/generate_escaped_debug_output.rb

require 'json'

# Built from a character code so the escaping level stays unambiguous in this source file.
BACKSLASH = 92.chr
HOST = 'orders-api.example.com'

# Stands in for the bullet until the very end of generation, when it becomes a single-backslash
# unicode escape (property 7). Deliberately not "*", which would collide with "Accept: */*".
BULLET_PLACEHOLDER = '~BULLET~'

UNICODE_ESCAPES = { '<' => 'u003c', '>' => 'u003e', '&' => 'u0026' }.freeze

REQUEST_HEADERS = [
  'Content-Type: application/json',
  'Accept-Encoding: identity',
  # No CRLF after the redacted value: the filter that redacts the token eats the delimiter, so the
  # next header runs into it. A real quirk of filtered debug output, and the parser preserves it.
  'X-Auth-Token: [FILTERED]Accept: */*',
  'User-Agent: Ruby',
  'Connection: close',
  "Host: #{HOST}",
  'Content-Length: 1180'
].freeze

# Mixes HTML that the API unicode-escapes with bullets that survive at a shallower depth, plus a
# blank line, so the multi-line decoding is checked end to end (properties 1 and 7).
ITEM_DESCRIPTION = <<~DESCRIPTION.chomp
  Sprocket Assembly - 12 tooth <span class="legacy-part">This revision is no longer stocked</span>
  <strong>Includes</strong>
  #{BULLET_PLACEHOLDER} Hardened steel bushing
  #{BULLET_PLACEHOLDER} Mounting plate & shims

  <strong>Not included</strong>
  #{BULLET_PLACEHOLDER} Drive belt
DESCRIPTION

REQUEST_PAYLOAD = {
  orderId: 'ORD-00000001',
  currency: 'USD',
  totalCents: 15_500,
  customer: {
    firstName: 'Ada',
    lastName: 'Lovelace',
    email: 'ada@example.com',
    ipAddress: '203.0.113.10'
  },
  paymentToken: '[FILTERED]',
  items: [
    {
      sku: 'SPR-00012',
      description: ITEM_DESCRIPTION,
      quantity: 2,
      unitPriceCents: 7000,
      taxable: true
    },
    {
      sku: 'COG-00042',
      description: 'Cog, 8 tooth',
      quantity: 1,
      unitPriceCents: 1500,
      taxable: false
    }
  ],
  # Property 6: values that must come out of the parser with their backslashes intact.
  # linePattern is the ordering guard -- a naive sequential unescape turns it into a real CRLF.
  diagnostics: {
    logPath: "C:#{BACKSLASH}logs#{BACKSLASH}orders.txt",
    linePattern: "#{BACKSLASH}r#{BACKSLASH}n",
    # Property 5: a real tab, inside the JSON payload this time.
    columnSeparator: "sku\tqty"
  },
  metadata: { note: 'Order for Invoice #10000001' }
}.freeze

RESPONSE_HEADERS = [
  'Date: Sun, 26 Jul 2026 13:51:21 GMT',
  'Content-Type: application/json;charset=UTF-8',
  'Transfer-Encoding: chunked',
  'Connection: close',
  'Cache-Control: no-cache, no-store, private, must-revalidate, max-age=0',
  'x-content-type-options: nosniff',
  'x-request-id: REQ-00000001',
  # Property 5: a real tab in a header value (HTAB is legal in a field value), which the capture
  # escapes to "\t". This is the only place the tab branch gets exercised outside a JSON string.
  "x-trace-detail: validate\tprice\tpersist",
  'strict-transport-security: max-age=31536000; includeSubDomains',
  'Set-Cookie: session=0123456789ABCDEF0123456789ABCDEF; Path=/; Secure; HttpOnly',
  'Server: example-gateway'
].freeze

RESPONSE_PAYLOAD = {
  status: 422,
  errorCode: 'E1042',
  message: 'items[1].quantity must be greater than zero',
  errorType: 'validation',
  requestId: 'REQ-00000001'
}.freeze

# The capture reached us in layers: the API unicode-escapes HTML in its JSON, the whole debug line
# is then escaped once (inspect-style), and only afterwards does a transport layer escape the
# remaining non-ASCII. That last step is why the bullets sit one level shallower than the
# neighbouring < sequences -- BULLET_PLACEHOLDER is substituted after escape_once has run.
def html_escaped_json(payload)
  JSON.generate(payload).gsub(/[<>&]/) { |char| "#{BACKSLASH}#{UNICODE_ESCAPES[char]}" }
end

def escape_once(text)
  text.gsub(/[\\"\r\n\t]/) do |char|
    case char
    when BACKSLASH then BACKSLASH * 2
    when '"' then %(#{BACKSLASH}")
    when "\r" then "#{BACKSLASH}r"
    when "\n" then "#{BACKSLASH}n"
    when "\t" then "#{BACKSLASH}t"
    end
  end
end

def quoted_and_escaped(text)
  escape_once(%("#{text}"))
end

request_body = html_escaped_json(REQUEST_PAYLOAD)
response_body = html_escaped_json(RESPONSE_PAYLOAD)

lines = []

# Connection preamble, then the request. Both are padded with two blank lines per entry.
[
  "opening connection to #{HOST}:443...",
  'opened',
  "starting SSL for #{HOST}:443...",
  'SSL established, protocol: TLSv1.3, cipher: TLS_AES_256_GCM_SHA384'
].each { |line| lines.push(line, '', '') }

request_line = "POST /v1/orders HTTP/1.1\r\n#{REQUEST_HEADERS.join("\r\n")}\r\n\r\n"
# Property 3: the marker keeps its trailing space and stands alone on its own line.
lines.push('<- ', quoted_and_escaped(request_line), '', '')
lines.push('<- ', quoted_and_escaped(request_body), '', '')

# The response side is padded with a single blank line per entry.
response_entries = ["HTTP/1.1 422 Unprocessable Entity\r\n"]
response_entries.concat(RESPONSE_HEADERS.map { |header| "#{header}\r\n" })
# Blank line closing the headers, then the chunk size. The parser folds the chunk size in with the
# headers; that is pre-existing behaviour this fixture pins rather than changes.
response_entries.push("\r\n", "#{response_body.bytesize.to_s(16)}\r\n")
response_entries.each { |entry| lines.push("-> #{quoted_and_escaped(entry)}", '') }

lines.push("reading #{response_body.bytesize} bytes...", '')
lines.push("-> #{quoted_and_escaped(response_body)}", '')
lines.push("read #{response_body.bytesize} bytes", '')
lines.push('reading 2 bytes...', '')
lines.push("-> #{quoted_and_escaped("\r\n")}", '')
lines.push('read 2 bytes', '')
lines.push("-> #{quoted_and_escaped("0\r\n")}", '')
lines.push("-> #{quoted_and_escaped("\r\n")}", '')
lines.push('Conn close', '')

output = "#{lines.join("\n")}\n"
# The shallower escaping level described above (property 7).
output = output.gsub(BULLET_PLACEHOLDER, "#{BACKSLASH}u2022")

File.write(File.expand_path('escaped_debug_output.txt', __dir__), output)
puts "Wrote #{output.bytesize} bytes"
