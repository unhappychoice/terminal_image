# frozen_string_literal: true

require 'stringio'
require 'terminal_image'

RSpec.describe TerminalImage::AnsiEncoder do # rubocop:disable Metrics/BlockLength
  let(:red) { ChunkyPNG::Color.rgb(255, 0, 0) }
  let(:blue) { ChunkyPNG::Color.rgb(0, 0, 255) }
  let(:transparent) { ChunkyPNG::Color::TRANSPARENT }

  def png(rows)
    image = ChunkyPNG::Image.new(rows.first.size, rows.size)
    rows.each_with_index { |row, y| row.each_with_index { |color, x| image[x, y] = color } }
    StringIO.new(image.to_blob)
  end

  def fg(red, green, blue) = "\e[38;2;#{red};#{green};#{blue}m"

  def bg(red, green, blue) = "\e[48;2;#{red};#{green};#{blue}m"

  describe '.encode' do # rubocop:disable Metrics/BlockLength
    it 'draws two pixel rows per cell with an upper half block' do
      expect(described_class.encode(png([[red], [blue]]), width: 80))
        .to eq("#{fg(255, 0, 0)}#{bg(0, 0, 255)}▀\e[0m")
    end

    it 'formats every channel value in foreground and background escapes' do
      channels = Array.new(256) { |value| [value, 255 - value, (value + 128) % 256] }
      row = channels.map { |rgb| ChunkyPNG::Color.rgb(*rgb) }
      cells = channels.zip(channels.reverse).map { |upper, lower| "#{fg(*upper)}#{bg(*lower)}▀" }

      expect(described_class.encode(png([row, row.reverse]), width: 256)).to eq("#{cells.join}\e[0m")
    end

    it 'sets each color once in an 80-column solid white row' do
      white = ChunkyPNG::Color.rgb(255, 255, 255)
      rows = [Array.new(80, white), Array.new(80, white)]

      expect(described_class.encode(png(rows), width: 80))
        .to eq("#{fg(255, 255, 255)}#{bg(255, 255, 255)}#{'▀' * 80}\e[0m")
    end

    it 'updates each color independently and reuses RGB across visible alpha values' do
      translucent_red = ChunkyPNG::Color.rgba(255, 0, 0, 128)
      rows = [[red, translucent_red, blue], [blue, red, red]]

      expect(described_class.encode(png(rows), width: 80))
        .to eq("#{fg(255, 0, 0)}#{bg(0, 0, 255)}▀#{bg(255, 0, 0)}▀#{fg(0, 0, 255)}▀\e[0m")
    end

    it 'restores the default background for transparency and reuses the foreground after a blank' do
      rows = [[red, transparent, transparent, red], [blue, transparent, red, blue]]

      expect(described_class.encode(png(rows), width: 80))
        .to eq("#{fg(255, 0, 0)}#{bg(0, 0, 255)}▀\e[49m ▄#{bg(0, 0, 255)}▀\e[0m")
    end

    it 'keeps the default background below the last row of an odd-height image' do
      expect(described_class.encode(png([[red]]), width: 80)).to eq("#{fg(255, 0, 0)}\e[49m▀\e[0m")
    end

    it 'uses a lower half block when only the bottom pixel is visible' do
      expect(described_class.encode(png([[transparent], [blue]]), width: 80)).to eq("#{fg(0, 0, 255)}\e[49m▄\e[0m")
    end

    it 'prints a blank cell when both pixels are transparent' do
      expect(described_class.encode(png([[transparent], [transparent]]), width: 80)).to eq("\e[49m \e[0m")
    end

    it 'preserves the exact escapes across runs of all four visibility combinations' do
      visible = ChunkyPNG::Color.rgba(0, 0, 0, 128)
      hidden = ChunkyPNG::Color.rgba(255, 0, 0, 127)
      rows = [[visible, hidden, hidden, visible], [visible, visible, hidden, hidden]]
      rows = rows.map { |row| row.flat_map { |pixel| [pixel] * 20 } }
      expected = "#{fg(0, 0, 0)}#{bg(0, 0, 0)}#{'▀' * 20}\e[49m#{'▄' * 20}#{' ' * 20}#{'▀' * 20}\e[0m"

      expect(described_class.encode(png(rows), width: 80).bytes).to eq(expected.bytes)
    end

    [false, true].each do |interlace|
      it "rejects an impossible preview before decoding (interlace: #{interlace})" do
        image = ChunkyPNG::Image.new(2, 3, transparent)
        blob = image.to_blob(interlace: interlace)
        row = "\e[49m  \e[0m"
        stub_const('TerminalImage::RetainedOutput::MAX_BYTES', row.bytesize * 2)
        expect(TerminalImage::PngPreviewDecoder).not_to receive(:each_row)

        expect { described_class.encode(StringIO.new(blob), width: 80) }
          .to raise_error(TerminalImage::ImageTooLarge, /ANSI output exceeds/)
      end
    end

    it 'accepts a transparent preview fitted exactly to the byte limit' do
      image = ChunkyPNG::Image.new(4, 6, transparent)
      expected = "\e[49m  \e[0m\n\e[49m  \e[0m"
      stub_const('TerminalImage::RetainedOutput::MAX_BYTES', expected.bytesize)

      expect(described_class.encode(StringIO.new(image.to_blob), width: 2)).to eq(expected)
    end

    it 'preserves complete ANSI rows and their separator at the byte limit' do
      expected = "#{fg(255, 0, 0)}#{bg(255, 0, 0)}▀\e[0m\n#{fg(0, 0, 255)}#{bg(0, 0, 255)}▀\e[0m"
      stub_const('TerminalImage::RetainedOutput::MAX_BYTES', expected.bytesize)

      image = png([[red], [red], [blue], [blue]])
      expect(described_class.encode(image, width: 80)).to eq(expected)

      stub_const('TerminalImage::RetainedOutput::MAX_BYTES', expected.bytesize - 1)
      expect { described_class.encode(image, width: 80) }
        .to raise_error(TerminalImage::ImageTooLarge, /ANSI output exceeds/)
    end

    it 'counts both changed color escapes against the byte limit' do
      expected = "#{fg(255, 0, 0)}#{bg(0, 0, 255)}▀#{fg(0, 0, 255)}#{bg(255, 0, 0)}▀\e[0m"
      stub_const('TerminalImage::RetainedOutput::MAX_BYTES', expected.bytesize - 1)

      expect { described_class.encode(png([[red, blue], [blue, red]]), width: 80) }
        .to raise_error(TerminalImage::ImageTooLarge, /ANSI output exceeds/)
    end

    it 'stops at the first cell that cannot fit with the row reset' do
      two_cells = "#{fg(255, 0, 0)}#{bg(0, 0, 255)}▀▀\e[0m"
      stub_const('TerminalImage::RetainedOutput::MAX_BYTES', two_cells.bytesize - 1)
      expect(described_class).to receive(:cell_glyph).twice.and_call_original

      expect { described_class.encode(png([[red, red, blue], [blue, blue, red]]), width: 80) }
        .to raise_error(TerminalImage::ImageTooLarge, /ANSI output exceeds/)
    end

    it 'stops rendering when the next row and its separator would exceed the byte limit' do
      row = "#{fg(255, 0, 0)}#{bg(255, 0, 0)}▀\e[0m"
      stub_const('TerminalImage::RetainedOutput::MAX_BYTES', row.bytesize * 2)
      expect(described_class).to receive(:encode_line).twice.and_call_original

      expect { described_class.encode(png([[red]] * 6), width: 80) }
        .to raise_error(TerminalImage::ImageTooLarge, /ANSI output exceeds/)
    end

    it 'encodes and resets every line of a tall odd-height image with transparency' do
      rows = ([[transparent, red], [blue, transparent]] * 500) + [[red, transparent]]
      image = ChunkyPNG::Image.new(2, rows.size, rows.flatten)
      blob = image.to_blob(color_mode: ChunkyPNG::COLOR_TRUECOLOR_ALPHA)
      paired_line = "#{fg(0, 0, 255)}\e[49m▄#{fg(255, 0, 0)}▀\e[0m\n"
      last_line = "#{fg(255, 0, 0)}\e[49m▀ \e[0m"
      expected = (paired_line * 500) + last_line
      expect(described_class.encode(StringIO.new(blob), width: 80)).to eq(expected)
    end

    {
      truecolor: [ChunkyPNG::COLOR_TRUECOLOR, 8, [255, 0, 0]],
      truecolor_alpha: [ChunkyPNG::COLOR_TRUECOLOR_ALPHA, 8, nil],
      indexed: [ChunkyPNG::COLOR_INDEXED, 2, nil],
      grayscale: [ChunkyPNG::COLOR_GRAYSCALE, 4, [0]],
      grayscale_alpha: [ChunkyPNG::COLOR_GRAYSCALE_ALPHA, 8, nil]
    }.each do |format, (mode, depth, key)|
      it "matches full decoding for unscaled #{format} PNGs with every filter" do
        gray = ChunkyPNG::Color.grayscale(85)
        image = ChunkyPNG::Image.new(5, 3, [red, gray, blue, transparent, gray] * 3)

        (ChunkyPNG::FILTER_NONE..ChunkyPNG::FILTER_PAETH).each do |filter|
          stream = image.to_datastream(color_mode: mode, bit_depth: depth, filtering: filter)
          stream.transparency_chunk = ChunkyPNG::Chunk::Transparency.new('tRNS', key.pack('n*')) if key
          blob = stream.to_blob
          reference = ChunkyPNG::Image.from_blob(blob)
          expected = (0...reference.height).step(2).map do |y|
            bottom = y + 1 < reference.height ? reference.row(y + 1) : []
            described_class.send(:encode_line, reference.row(y), bottom)
          end.join("\n")

          expect(described_class.encode(StringIO.new(blob), width: 80)).to eq(expected)
        end
      end
    end

    it 'raises for a trailing IDAT CRC after emitting complete row pairs' do
      stream = ChunkyPNG::Image.new(2, 4, red).to_datastream
      stream.data_chunks << ChunkyPNG::Chunk::ImageData.new('IDAT', ''.b)
      blob = stream.to_blob
      crc_byte = blob.rindex('IEND') - 5
      blob.setbyte(crc_byte, blob.getbyte(crc_byte) ^ 1)
      rows = []

      expect { described_class.each_row(StringIO.new(blob), width: 80) { |row| rows << row } }
        .to raise_error(ChunkyPNG::CRCMismatch)
      expect(rows.size).to eq(2)
    end

    it 'scales wide images down to the given width, keeping the aspect ratio' do
      lines = described_class.encode(File.open('spec/files/sample.png'), width: 30).lines

      expect(lines.size).to eq(15)
      expect(lines.map { |line| line.scan(/[▀▄ ]/).size }).to all(eq(30))
    end

    it 'does not scale images up' do
      lines = described_class.encode(png([[red, blue], [blue, red]]), width: 80).lines

      expect(lines.first.scan('▀').size).to eq(2)
    end

    it 'reads the file from the beginning' do
      file = png([[red]])
      file.read

      expect(described_class.encode(file, width: 80)).to include(fg(255, 0, 0))
    end

    it 'skips text chunks before parsing them and preserves indexed colors and transparency' do
      image = ChunkyPNG::Image.new(1, 2, [transparent, blue])
      stream = image.to_datastream(color_mode: ChunkyPNG::COLOR_INDEXED)
      plain_png = stream.to_blob
      stream.other_chunks = [
        ChunkyPNG::Chunk::Text.new('Title', 'Sample'),
        ChunkyPNG::Chunk::CompressedText.new('Comment', 'Sample'),
        ChunkyPNG::Chunk::InternationalText.new('Title', 'Sample', 'en', 'Title', ChunkyPNG::COMPRESSED_CONTENT)
      ]
      stream.other_chunks.each { |chunk| expect(chunk.class).not_to receive(:read) }

      expected = described_class.encode(StringIO.new(plain_png), width: 80)
      expect(expected).to eq("#{fg(0, 0, 255)}\e[49m▄\e[0m")
      expect(described_class.encode(StringIO.new(stream.to_blob), width: 80)).to eq(expected)
    end

    it 'validates the CRC of retained PNG chunks' do
      blob = png([[red]]).string
      blob.setbyte(-1, blob.getbyte(-1) ^ 1)

      expect { described_class.encode(StringIO.new(blob), width: 80) }
        .to raise_error(ChunkyPNG::CRCMismatch)
    end

    it 'rejects parsed dimensions above the pixel limit before fitting a preview' do
      stream = ChunkyPNG::Image.new(1, 1, red).to_datastream
      stream.header_chunk.width = stream.header_chunk.height = 10_000
      expect(TerminalImage::PreviewSize).not_to receive(:fit)
      expect(TerminalImage::PngDownsampler).not_to receive(:new)

      expect { described_class.encode(StringIO.new(stream.to_blob), width: 80) }
        .to raise_error(TerminalImage::ImageTooLarge, /10000x10000/)
    end

    it 'rejects duplicate headers before fitting a preview' do
      stream = ChunkyPNG::Image.new(2, 2, red).to_datastream
      stream.other_chunks << stream.header_chunk.dup
      expect(TerminalImage::PreviewSize).not_to receive(:fit)
      expect(TerminalImage::PngDownsampler).not_to receive(:new)

      expect { described_class.encode(StringIO.new(stream.to_blob), width: 1) }
        .to raise_error(ChunkyPNG::ExpectationFailed, 'Duplicate IHDR chunk')
    end

    it 'rejects a PNG with a text chunk before its header' do
      blob = png([[red]]).string
      comment = StringIO.new(''.b)
      ChunkyPNG::Chunk::Text.new('Title', 'Sample').write(comment)
      blob.insert(ChunkyPNG::Datastream::SIGNATURE.bytesize, comment.string)
      expect(TerminalImage::PreviewSize).not_to receive(:fit)

      expect { described_class.encode(StringIO.new(blob), width: 80) }
        .to raise_error(ChunkyPNG::ExpectationFailed, 'IHDR must be the first PNG chunk')
    end

    it 'stops inflating excess image data before the complete stream is produced' do
      stream = ChunkyPNG::Image.new(1, 1, red).to_datastream(color_mode: ChunkyPNG::COLOR_TRUECOLOR)
      excess_scanlines = "\0".b * 32_768
      stream.data_chunks = ChunkyPNG::Chunk::ImageData.split_in_chunks(excess_scanlines)
      inflater = Zlib::Inflate.new
      inflated_bytes = nil
      allow(Zlib::Inflate).to receive(:new).and_return(inflater)
      allow(inflater).to receive(:inflate).and_wrap_original do |inflate, input, &append|
        inflate.call(input, &append)
      ensure
        inflated_bytes = inflater.total_out
      end

      expect { described_class.encode(StringIO.new(stream.to_blob), width: 80) }
        .to raise_error(TerminalImage::ImageTooLarge, 'PNG scanlines exceed 4 bytes')
      expect(inflated_bytes).to be_between(5, excess_scanlines.bytesize - 1)
      expect(inflater).to be_closed
    end

    it 'uses the scanline decoder for an unscaled packed Adam7 PNG split across IDAT chunks' do
      image = ChunkyPNG::Image.new(5, 3, [red, blue, red, blue, red] * 3)
      options = { color_mode: ChunkyPNG::COLOR_INDEXED, bit_depth: 1 }
      stream = image.to_datastream(**options, interlace: true)
      stream.data_chunks = stream.data_chunks.first.content.bytes.each_slice(3).map do |bytes|
        ChunkyPNG::Chunk::ImageData.new('IDAT', bytes.pack('C*'))
      end

      expect(ChunkyPNG::Image).not_to receive(:from_datastream)

      expected = [
        described_class.send(:encode_line, image.row(0), image.row(1)),
        described_class.send(:encode_line, image.row(2), [])
      ].join("\n")
      expect(described_class.encode(StringIO.new(stream.to_blob), width: 80)).to eq(expected)
    end
  end

  describe '.terminal_width' do
    it 'prefers a positive console width over COLUMNS' do
      allow(IO).to receive(:console).and_return(instance_double(IO, winsize: [24, 100]))
      allow(ENV).to receive(:fetch).with('COLUMNS', nil).and_return('42')

      expect(described_class.terminal_width).to eq(100)
    end

    it 'falls back to COLUMNS when the console reports zero columns' do
      allow(IO).to receive(:console).and_return(instance_double(IO, winsize: [24, 0]))
      allow(ENV).to receive(:fetch).with('COLUMNS', nil).and_return('42')

      expect(described_class.terminal_width).to eq(42)
    end

    it 'falls back to COLUMNS without a console' do
      allow(IO).to receive(:console).and_return(nil)
      allow(ENV).to receive(:fetch).with('COLUMNS', nil).and_return('42')

      expect(described_class.terminal_width).to eq(42)
    end

    [IOError, NotImplementedError].each do |error|
      { '42' => 42, nil => 80 }.each do |columns, width|
        it "uses #{width} columns when winsize raises #{error} and COLUMNS is #{columns.inspect}" do
          console = instance_double(IO)
          allow(IO).to receive(:console).and_return(console)
          allow(console).to receive(:winsize).and_raise(error)
          allow(ENV).to receive(:fetch).with('COLUMNS', nil).and_return(columns)

          expect(described_class.terminal_width).to eq(width)
        end
      end
    end

    [nil, '', 'invalid', '0', '-1', '12px', '1.5', '1e2'].each do |columns|
      it "falls back to 80 columns without a console when COLUMNS is #{columns.inspect}" do
        allow(IO).to receive(:console).and_return(nil)
        allow(ENV).to receive(:fetch).with('COLUMNS', nil).and_return(columns)

        expect(described_class.terminal_width).to eq(80)
      end
    end
  end
end
