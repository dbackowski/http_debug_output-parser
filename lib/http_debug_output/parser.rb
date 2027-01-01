# frozen_string_literal: true

require_relative 'parser/version'
require 'json'
require 'zlib'

module HttpDebugOutput
  # Parses the first request/response exchange found in the debug output.
  class Parser
    SENT = '<-'
    READING = 'reading'

    # Net::HTTP writes one String#dump'ed entry per line. Some log pipelines escape the surrounding
    # quotes as well (\"...\") and put the marker on its own line, hence the \s+ and the backreference.
    DUMPED_ENTRY = /^(?<marker><-|->)\s+(?<quote>\\?")(?<text>.*)\k<quote>[ \t]*$|^reading /

    # Already unescaped output: an entry may span lines and contain bare quotes, so it only ends at
    # a quote followed by the next log line.
    RAW_ENTRY = /^(?<marker><-|->) "(?<text>.*?)"(?=\s*(?:^(?:<-|->|reading|read|Conn) |\z))|^reading /m

    # Escape sequences String#dump produces. Surrogate halves (\ud83d) are not among them: those are
    # JSON escapes and are left for JSON.parse.
    ESCAPE_SEQUENCE = /\\(?:x\h{2}|u\{\h+\}|u(?![dD][89a-fA-F])\h{4}|[\\"#abefnrtv])/

    def initialize(debug_output)
      @debug_output = debug_output
    end

    def call
      sent, received = first_exchange

      {
        request: parse_request(sent),
        response: parse_response(received)
      }
    end

    private

    def parse_request(sent)
      return if sent.empty?

      # Net::HTTP writes the whole head at once and the body separately.
      head, *body = sent.map(&:last)
      start_line, *headers = head_lines(head)
      method, path, protocol = start_line.split

      { method:, path:, protocol:, headers:, payload: parse_payload(body.join, headers) }
    end

    def parse_response(received)
      head = received.take_while { |_, text| !text.chomp.empty? }
      return if head.empty?

      start_line, *headers = head_lines(head.map(&:last).join)
      protocol, status, *message = start_line.split
      body = response_body(received.drop(head.count), headers)

      { protocol:, status:, message: message.join(' '), headers:, payload: parse_payload(body, headers) }
    end

    # Decoded text may be invalid UTF-8 (Latin-1 headers, binary bodies), which a regexp raises on.
    def head_lines(head)
      head.lines(chomp: true).reject(&:empty?)
    end

    # Every body read is announced by a "reading ..." line. In a chunked response each chunk takes
    # two reads, the data and its trailing CRLF; chunk sizes are never announced.
    def response_body(entries, headers)
      reads = entries.slice_before { |marker, _| marker == READING }
                     .select { |read| read.first.first == READING }
      reads = reads.each_slice(2).map(&:first) if header?(headers, 'transfer-encoding', /\bchunked\b/i)
      reads.flatten(1).map(&:last).join
    end

    def header?(headers, name, pattern)
      headers.any? do |header|
        key, value = header.scrub.split(':', 2)
        key.casecmp?(name) && value.to_s.match?(pattern)
      end
    end

    def parse_payload(body, headers)
      return if body.empty?

      body = decompress(body) if header?(headers, 'content-encoding', /\A\s*(?:x-)?(?:gzip|deflate)\s*\z/i)
      JSON.parse(body)
    rescue JSON::ParserError
      body
    end

    # Adding 32 to the window size detects gzip and zlib headers, as Net::HTTP does. A body that is
    # truncated, or was logged already decompressed, is returned unchanged.
    def decompress(body)
      inflater = Zlib::Inflate.new(Zlib::MAX_WBITS + 32)
      (inflater.inflate(body) + inflater.finish).force_encoding(Encoding::UTF_8)
    rescue Zlib::Error
      body
    ensure
      inflater&.close
    end

    def first_exchange
      exchange = entries.drop_while { |marker, _| marker != SENT }
      sent = exchange.take_while { |marker, _| marker == SENT }
      [sent, exchange.drop(sent.count).take_while { |marker, _| marker != SENT }]
    end

    # [marker, text] pairs in log order.
    def entries
      escaped = escaped?
      entry = escaped ? DUMPED_ENTRY : RAW_ENTRY

      @debug_output.to_enum(:scan, entry).map do
        match = Regexp.last_match
        next [READING, ''] unless match[:marker]

        [match[:marker], escaped ? unescape(match[:text]) : match[:text]]
      end
    end

    def escaped?
      !@debug_output.include?("\r") && @debug_output.include?('\r\n')
    end

    # Decoded one sequence at a time, as bytes, because String#undump rejects a string that mixes
    # \x and \u escapes or contains non-ASCII characters.
    def unescape(text)
      text.b.gsub(ESCAPE_SEQUENCE) { |sequence| %("#{sequence}").undump.b }.force_encoding(Encoding::UTF_8)
    end
  end
end
