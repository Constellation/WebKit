#!/usr/bin/env ruby
#
# Copyright (c) 2026 Apple Inc. All rights reserved.
#
# Redistribution and use in source and binary forms, with or without
# modification, are permitted provided that the following conditions
# are met:
# 1. Redistributions of source code must retain the above copyright
#    notice, this list of conditions and the following disclaimer.
# 2. Redistributions in binary form must reproduce the above copyright
#    notice, this list of conditions and the following disclaimer in the
#    documentation and/or other materials provided with the distribution.
#
# THIS SOFTWARE IS PROVIDED BY APPLE INC. AND ITS CONTRIBUTORS ``AS IS''
# AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO,
# THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR
# PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL APPLE INC. OR ITS CONTRIBUTORS
# BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR
# CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF
# SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS
# INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN
# CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE)
# ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF
# THE POSSIBILITY OF SUCH DAMAGE.

# Generates WTF::AtomStrings, the process-wide static atoms, from AtomStrings.yaml.
#
# Each YAML list entry is either a plain string, or a mapping with "string", an optional "name" (required when the
# string is not a valid C++ identifier), and optional "aliases", a list of extra names for the same atom. The accessor
# is the name (default: the string) followed by "Atom". The 256 single Latin-1 characters are always generated; an
# entry with a one-character string names that character's atom.

require "json"
require "optparse"
require "psych"

SINGLE_CHARACTER_COUNT = 256
IDENTIFIER = /\A[A-Za-z_][A-Za-z0-9_]*\z/
RESERVED_NAMES = ["singleCharacter", "null", "empty"]

RAPID_SECRET = [0x2d358dccaa6c78a5, 0x8bb84b93962eacc9, 0x4b33a62ed433d4a3]
MASK64 = 0xFFFFFFFFFFFFFFFF
HASH_FLAG_COUNT = 8
MASK_HASH = (1 << (32 - HASH_FLAG_COUNT)) - 1
AVOID_ZERO_HASH = 0x80000000 >> HASH_FLAG_COUNT

def rapid_mul128(a, b)
    r = a * b
    [r & MASK64, (r >> 64) & MASK64]
end

def rapid_mix(a, b)
    lo, hi = rapid_mul128(a, b)
    lo ^ hi
end

def rapid_read64(codes, off)
    codes[off] | (codes[off + 1] << 8) | (codes[off + 2] << 16) | (codes[off + 3] << 24) |
        (codes[off + 4] << 32) | (codes[off + 5] << 40) | (codes[off + 6] << 48) | (codes[off + 7] << 56)
end

def rapid_read32(codes, off)
    codes[off] | (codes[off + 1] << 8) | (codes[off + 2] << 16) | (codes[off + 3] << 24)
end

def rapid_read_small(codes, off, k)
    (codes[off] << 56) | (codes[off + (k >> 1)] << 32) | codes[off + k - 1]
end

# Must match WTF::RapidHash::computeHashAndMaskTop8Bits<char> in Source/WTF/wtf/text/RapidHash.h.
def rapidhash_and_mask_top8_bits(codes)
    len = codes.length
    seed = rapid_mix(0 ^ RAPID_SECRET[0], RAPID_SECRET[1]) ^ len
    if len <= 16
        if len >= 4
            delta = len >= 8 ? 4 : 0
            a = (rapid_read32(codes, 0) << 32) | rapid_read32(codes, len - 4)
            b = (rapid_read32(codes, delta) << 32) | rapid_read32(codes, len - 4 - delta)
        elsif len > 0
            a = rapid_read_small(codes, 0, len)
            b = 0
        else
            a = 0
            b = 0
        end
    else
        i = len
        off = 0
        if i > 48
            see1 = seed
            see2 = seed
            loop do
                seed = rapid_mix(rapid_read64(codes, off) ^ RAPID_SECRET[0], rapid_read64(codes, off + 8) ^ seed)
                see1 = rapid_mix(rapid_read64(codes, off + 16) ^ RAPID_SECRET[1], rapid_read64(codes, off + 24) ^ see1)
                see2 = rapid_mix(rapid_read64(codes, off + 32) ^ RAPID_SECRET[2], rapid_read64(codes, off + 40) ^ see2)
                off += 48
                i -= 48
                break unless i >= 48
            end
            seed ^= see1 ^ see2
        end
        if i > 16
            seed = rapid_mix(rapid_read64(codes, off) ^ RAPID_SECRET[2], rapid_read64(codes, off + 8) ^ seed ^ RAPID_SECRET[1])
            if i > 32
                seed = rapid_mix(rapid_read64(codes, off + 16) ^ RAPID_SECRET[2], rapid_read64(codes, off + 24) ^ seed)
            end
        end
        a = rapid_read64(codes, off + i - 16)
        b = rapid_read64(codes, off + i - 8)
    end

    a ^= RAPID_SECRET[1]
    b ^= seed
    a_lo, a_hi = rapid_mul128(a, b)
    hash = rapid_mix(a_lo ^ RAPID_SECRET[0] ^ len, a_hi ^ RAPID_SECRET[1]) & MASK_HASH
    hash != 0 ? hash : AVOID_ZERO_HASH
end

Entry = Struct.new(:string, :name, :aliases, :index, :source, :line)

def fail_with(message)
    $stderr.puts "GenerateAtomStrings.rb: error: #{message}"
    exit 1
end

def scalar_value(node, input, what)
    fail_with("#{input}:#{node.start_line + 1}: #{what} must be a scalar") unless node.is_a?(Psych::Nodes::Scalar)
    node.value
end

def parse_entries(input)
    document = Psych.parse_file(input)
    root = document && document.root
    fail_with("#{input}: top level must be a list") unless root.is_a?(Psych::Nodes::Sequence)

    root.children.map do |node|
        line = node.start_line + 1
        if node.is_a?(Psych::Nodes::Scalar)
            Entry.new(node.value, nil, [], nil, input, line)
        elsif node.is_a?(Psych::Nodes::Mapping)
            fields = {}
            node.children.each_slice(2) do |key, value|
                key = scalar_value(key, input, "key")
                fail_with("#{input}:#{line}: unknown key \"#{key}\"") unless ["string", "name", "aliases"].include?(key)
                fail_with("#{input}:#{line}: duplicate key \"#{key}\"") if fields.key?(key)
                if key == "aliases"
                    fail_with("#{input}:#{line}: \"aliases\" must be a list") unless value.is_a?(Psych::Nodes::Sequence)
                    fields[key] = value.children.map { |child| scalar_value(child, input, "alias") }
                else
                    fields[key] = scalar_value(value, input, "\"#{key}\"")
                end
            end
            fail_with("#{input}:#{line}: mapping entry needs \"string\"") unless fields.key?("string")
            Entry.new(fields["string"], fields["name"], fields["aliases"] || [], nil, input, line)
        else
            fail_with("#{input}:#{line}: entry must be a string or a mapping")
        end
    end
end

def parse_event_names(input)
    root = JSON.parse(File.read(input))
    fail_with("#{input}: top level must be a JSON object") unless root.is_a?(Hash)

    root.keys.sort.map { |key| Entry.new(key, nil, [], nil, input, nil) }
end

def parse_dom_names(input)
    strings = []
    in_body = false
    File.readlines(input, chomp: true).each do |line|
        stripped = line.strip
        if stripped.empty?
            in_body = true
            next
        end
        next if stripped.start_with?("#", "//")
        if !in_body
            if stripped =~ /\AnamespaceURI\s*=\s*"([^"]+)"/
                strings << $1
            end
            next
        end
        token = stripped.split(/\s+/, 2).first
        next if token.nil? || token.include?("=")
        strings << token
        lowercase = token.downcase
        strings << lowercase if lowercase != token
    end
    strings.uniq.sort.map { |string| Entry.new(string, nil, [], nil, input, nil) }
end

def parse_font_names(input)
    strings = []
    File.readlines(input, chomp: true).each do |line|
        if line =~ /=\s*"([^"]+)"/
            strings << $1
        end
    end
    strings.uniq.sort.map { |string| Entry.new(string, nil, [], nil, input, nil) }
end

def parse_css_pseudo_selectors(input)
    root = JSON.parse(File.read(input))
    fail_with("#{input}: top level must be a JSON object") unless root.is_a?(Hash)

    strings = []
    pseudo_elements = root["pseudo-elements"] || {}
    pseudo_elements.each do |name, data|
        next unless data.is_a?(Hash)
        next unless data.key?("user-agent-part") || data.key?("user-agent-part-string")
        strings << name
        (data["aliases"] || []).each { |alias_name| strings << alias_name }
    end
    strings.uniq.sort.map { |string| Entry.new(string, nil, [], nil, input, nil) }
end

def parse_css_properties(input)
    root = JSON.parse(File.read(input))
    fail_with("#{input}: top level must be a JSON object") unless root.is_a?(Hash)

    strings = []
    (root["properties"] || {}).each_key { |name| strings << name }
    (root["descriptors"] || {}).each_value do |section|
        section.each_key { |name| strings << name } if section.is_a?(Hash)
    end
    strings.uniq.sort.map { |string| Entry.new(string, nil, [], nil, input, nil) }
end

def parse_css_values(input)
    strings = []
    File.readlines(input, chomp: true).each do |line|
        stripped = line.sub(%r{//.*}, "").strip
        next if stripped.empty? || stripped.start_with?("#")
        token = stripped.split(/\s+/, 2).first
        next if token.nil? || token.empty?
        strings << token
        lowercase = token.downcase
        strings << lowercase if lowercase != token
    end
    strings.uniq.sort.map { |string| Entry.new(string, nil, [], nil, input, nil) }
end

def format_location(entry)
    entry.line ? "#{entry.source}:#{entry.line}" : entry.source
end

def validate_and_index(entries, event_entries, table_only_entries)
    strings = {}
    names = {}
    nextIndex = SINGLE_CHARACTER_COUNT

    register_entry = lambda do |entry, named|
        where = format_location(entry)
        fail_with("#{where}: empty string; use emptyAtom()") if entry.string.empty?
        entry.string.each_char do |character|
            fail_with("#{where}: \"#{entry.string}\" has a character above U+00FF") if character.ord > 0xFF
        end
        if named
            if entry.name.nil?
                fail_with("#{where}: \"#{entry.string}\" is not a C++ identifier; give it a \"name\"") unless entry.string =~ IDENTIFIER
                entry.name = entry.string
            end
        end
        fail_with("#{where}: duplicate string \"#{entry.string}\" (first at #{format_location(strings[entry.string])})") if strings.key?(entry.string)
        strings[entry.string] = entry
        if named
            ([entry.name] + entry.aliases).each do |name|
                fail_with("#{where}: name \"#{name}\" is not a C++ identifier") unless name =~ IDENTIFIER
                fail_with("#{where}: name \"#{name}\" is reserved") if RESERVED_NAMES.include?(name)
                fail_with("#{where}: duplicate name \"#{name}\" (first at #{format_location(names[name])})") if names.key?(name)
                names[name] = entry
            end
        end

        if entry.string.length == 1
            entry.index = entry.string.ord
        else
            entry.index = nextIndex
            nextIndex += 1
        end
    end

    entries.each { |entry| register_entry.call(entry, true) }

    event_entries.each do |entry|
        if (existing = strings[entry.string])
            unless ([existing.name] + existing.aliases).include?(entry.string)
                fail_with("#{format_location(entry)}: event name \"#{entry.string}\" is already defined at #{format_location(existing)} as \"#{existing.name}\"; add \"#{entry.string}\" as an alias")
            end
            next
        end
        register_entry.call(entry, true)
        entries << entry
    end

    extra_entries = []
    table_only_entries.each do |entry|
        next if entry.string.length == 1 || strings.key?(entry.string)
        register_entry.call(entry, false)
        extra_entries << entry
    end

    [nextIndex, extra_entries]
end

def cpp_literal(codes)
    escaped = codes.map do |code|
        if code == 0x22
            "\\\""
        elsif code == 0x5C
            "\\\\"
        elsif code >= 0x20 && code < 0x7F
            code.chr
        else
            format("\\%03o", code)
        end
    end
    "\"#{escaped.join}\""
end

LICENSE = <<~END
/*
 * Copyright (C) 2026 Apple Inc. All rights reserved.
 *
 * Redistribution and use in source and binary forms, with or without
 * modification, are permitted provided that the following conditions
 * are met:
 * 1. Redistributions of source code must retain the above copyright
 *    notice, this list of conditions and the following disclaimer.
 * 2. Redistributions in binary form must reproduce the above copyright
 *    notice, this list of conditions and the following disclaimer in the
 *    documentation and/or other materials provided with the distribution.
 *
 * THIS SOFTWARE IS PROVIDED BY APPLE INC. AND ITS CONTRIBUTORS ``AS IS''
 * AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO,
 * THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR
 * PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL APPLE INC. OR ITS CONTRIBUTORS
 * BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR
 * CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF
 * SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS
 * INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN
 * CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE)
 * ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF
 * THE POSSIBILITY OF SUCH DAMAGE.
 */

// Generated by GenerateAtomStrings.rb from AtomStrings.yaml. Do not edit.
END

def write_header(path, entries, count)
    out = []
    out << LICENSE
    out << "#pragma once"
    out << ""
    out << "#include <array>"
    out << "#include <wtf/text/AtomString.h>"
    out << ""
    out << "#define WTF_FOR_EACH_STATIC_ATOM_STRING(macro) \\"
    entries.each { |entry| ([entry.name] + entry.aliases).each { |name| out << "    macro(#{name}) \\" } }
    out << ""
    out << ""
    out << "namespace WTF::AtomStrings {"
    out << ""
    out << "inline constexpr unsigned singleCharacterCount = #{SINGLE_CHARACTER_COUNT};"
    out << "inline constexpr unsigned count = #{count};"
    out << ""
    out << "struct Storage {"
    out << "    std::array<StaticAtomString, count> atoms;"
    out << "};"
    out << ""
    out << "inline const AtomString& singleCharacterAtom(Latin1Character character)"
    out << "{"
    out << "    SUPPRESS_MEMORY_UNSAFE_CAST return *reinterpret_cast<const AtomString*>(&data.atoms[character]);"
    out << "}"
    out << ""
    out << "template<unsigned index>"
    out << "inline const AtomString& staticAtom()"
    out << "{"
    out << "    SUPPRESS_MEMORY_UNSAFE_CAST return *reinterpret_cast<const AtomString*>(&std::get<index>(data.atoms));"
    out << "}"
    out << ""
    out << "inline const AtomString& staticAtom(unsigned index)"
    out << "{"
    out << "    SUPPRESS_MEMORY_UNSAFE_CAST return *reinterpret_cast<const AtomString*>(&data.atoms[index]);"
    out << "}"
    out << ""
    out << "inline ASCIILiteral staticAtomLiteral(unsigned index)"
    out << "{"
    out << "    return data.atoms[index].m_pointer->literal();"
    out << "}"
    out << ""
    entries.each do |entry|
        ([entry.name] + entry.aliases).each do |name|
            out << "inline const AtomString& #{name}Atom() { SUPPRESS_MEMORY_UNSAFE_CAST return *reinterpret_cast<const AtomString*>(&std::get<#{entry.index}>(data.atoms)); }"
        end
    end
    out << ""
    out << "} // namespace WTF::AtomStrings"
    File.write(path, out.join("\n") + "\n")
end

def write_data(path, entries, count)
    code_arrays = Array.new(count)
    (0...SINGLE_CHARACTER_COUNT).each { |code| code_arrays[code] = [code] }
    entries.each do |entry|
        code_arrays[entry.index] = entry.string.each_char.map(&:ord) if entry.index >= SINGLE_CHARACTER_COUNT
    end

    out = []
    out << LICENSE
    out << "#pragma once"
    out << ""
    out << "namespace WTF::AtomStrings {"
    out << ""
    out << "static constinit std::array<StringImpl::StaticStringImpl, count> impls { {"
    code_arrays.each do |codes|
        hash = rapidhash_and_mask_top8_bits(codes)
        out << "    StringImpl::StaticStringImpl(#{cpp_literal(codes)}, #{hash}U, StringImpl::StringAtom),"
    end
    out << "} };"
    out << ""
    out << "constinit const Storage data { { {"
    (0...count).each { |index| out << "    &impls[#{index}]," }
    out << "} } };"
    out << ""
    out << "} // namespace WTF::AtomStrings"
    File.write(path, out.join("\n") + "\n")
end

def write_map(path, entries)
    map = {}
    (0...SINGLE_CHARACTER_COUNT).each { |code| map[code.chr(Encoding::UTF_8)] = code }
    entries.each { |entry| map[entry.string] = entry.index }
    File.write(path, JSON.generate(map) + "\n")
end

options = { dom_names: [], font_names: [], css_pseudo_selectors: [], css_properties: [], css_values: [] }
OptionParser.new do |parser|
    parser.banner = "Usage: GenerateAtomStrings.rb --input AtomStrings.yaml [--event-names EventNames.json] [--dom-names FILE]... [--font-names FILE]... [--css-pseudo-selectors FILE]... [--css-properties FILE]... [--css-values FILE]... --header AtomStrings.h --data AtomStringsData.h [--map AtomStrings.json]"
    parser.on("--input PATH") { |value| options[:input] = value }
    parser.on("--event-names PATH") { |value| options[:event_names] = value }
    parser.on("--dom-names PATH") { |value| options[:dom_names] << value }
    parser.on("--font-names PATH") { |value| options[:font_names] << value }
    parser.on("--css-pseudo-selectors PATH") { |value| options[:css_pseudo_selectors] << value }
    parser.on("--css-properties PATH") { |value| options[:css_properties] << value }
    parser.on("--css-values PATH") { |value| options[:css_values] << value }
    parser.on("--header PATH") { |value| options[:header] = value }
    parser.on("--data PATH") { |value| options[:data] = value }
    parser.on("--map PATH") { |value| options[:map] = value }
end.parse!

[:input, :header, :data].each { |key| fail_with("missing --#{key}") unless options[key] }

entries = parse_entries(options[:input])
event_entries = options[:event_names] ? parse_event_names(options[:event_names]) : []
table_only_entries = []
options[:dom_names].each { |path| table_only_entries.concat(parse_dom_names(path)) }
options[:font_names].each { |path| table_only_entries.concat(parse_font_names(path)) }
options[:css_pseudo_selectors].each { |path| table_only_entries.concat(parse_css_pseudo_selectors(path)) }
options[:css_properties].each { |path| table_only_entries.concat(parse_css_properties(path)) }
options[:css_values].each { |path| table_only_entries.concat(parse_css_values(path)) }
count, extra_entries = validate_and_index(entries, event_entries, table_only_entries)
all_entries = entries + extra_entries
write_header(options[:header], entries, count)
write_data(options[:data], all_entries, count)
write_map(options[:map], all_entries) if options[:map]
