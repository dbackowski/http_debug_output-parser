# frozen_string_literal: true

require_relative 'parser/version'
require 'json'

module HttpDebugOutput
  class Parser
    ESCAPE_SEQUENCES = {
      '\\\\' => '\\',
      '\\r' => "\r",
      '\\n' => "\n",
      '\\t' => "\t",
      '\\"' => '"'
    }.freeze

    def initialize(debug_output)
      @debug_output = normalize(debug_output).split("\n")
    end

    def call
      {
        request: parse_request,
        response: parse_response
      }
    end

    private

    def parse_request
      lines = request_lines
      method, path, protocol = lines.first.split
      headers = headers_from(lines) { |line| line == '' }

      {
        method:,
        path:,
        protocol:,
        headers:,
        payload: parse_payload(lines[headers.count + 1..])
      }
    end

    def parse_response
      lines = response_lines
      protocol, status, *message = lines.first.split
      headers = headers_from(lines) { |line| line.start_with?('reading') }

      {
        protocol:,
        status:,
        message: message.join(' '),
        headers:,
        payload: parse_payload(lines[headers.count + 2..payload_end_index(lines) - 1])
      }
    end

    def request_lines
      @debug_output[find_range_for_start_and_end_strings('<- ', '-> ', last_occurence_of_end: false)]
        .map { |line| clean_line(line.gsub('<- ', '')) }
    end

    def response_lines
      @debug_output[find_range_for_start_and_end_strings('-> ', 'read ')]
        .map { |line| clean_line(line.gsub('-> ', '')) }
        .filter { |line| line != '' }
    end

    def headers_from(lines)
      lines[1..].take_while { |line| !yield(line) }
    end

    def payload_end_index(lines)
      lines.rindex { |line| line.start_with?('read ') } || lines.count
    end

    def parse_payload(lines)
      payload = lines.join
      payload.empty? ? nil : JSON.parse(payload)
    end

    def normalize(debug_output)
      return debug_output unless escaped?(debug_output)

      lines = debug_output.split("\n").reject { |line| line.strip.empty? }
      join_markers(lines).map { |line| unescape(line) }.join("\n")
    end

    def escaped?(debug_output)
      !debug_output.include?("\r") && debug_output.include?('\r\n')
    end

    def join_markers(lines)
      lines.each_with_object([]) do |line, joined|
        if joined.last&.match?(/\A(?:<-|->)\s*\z/)
          joined[-1] = "#{joined.last.strip} #{line}"
        else
          joined << line
        end
      end
    end

    def unescape(line)
      line.gsub(/\\(?:\\|r|n|t|")/) { |sequence| ESCAPE_SEQUENCES[sequence] }
    end

    def find_range_for_start_and_end_strings(start_index_string, end_index_string, last_occurence_of_end: true)
      start_index = @debug_output.find_index { |line| line.start_with?(start_index_string) }
      end_index_method = last_occurence_of_end ? :rindex : :find_index
      end_index = @debug_output.public_send(end_index_method) { |line| line.start_with?(end_index_string) }
      start_index..end_index - 1
    end

    def clean_line(line)
      line.gsub("\r", '').gsub(/\A"/, '').gsub(/"\Z/, '')
    end
  end
end
