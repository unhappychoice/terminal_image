# frozen_string_literal: true

require 'terminal_image'

RSpec.describe TerminalImage.const_get(:PngRowSampler) do
  it 'keeps the next sample pending across skipped rows and exhausts on the final match' do
    rows = described_class.new(8, 4)

    [1, 3, 5, 7].each_with_index do |row, target|
      expect(rows.take_target(row - 1)).to be_nil
      expect(rows.next_row).to eq(row)
      expect(rows.take_target(row)).to eq(target)
    end
    expect(rows.next_row).to be_nil
  end
end

RSpec.describe TerminalImage.const_get(:PngPassRows) do
  it 'starts exhausted when no sampled row belongs to the pass' do
    rows = described_class.new(8, 4, [1, 0])

    expect(rows.next_row).to be_nil
    expect(rows.take_target(0)).to be_nil
  end

  it 'matches pass-local rows while preserving target indices across skipped samples' do
    rows = described_class.new(12, 4, [1, 1])

    expect(rows.next_row).to eq(0)
    expect(rows.take_target(0)).to eq(0)
    expect(rows.take_target(1)).to be_nil
    expect(rows.next_row).to eq(3)
    expect(rows.take_target(3)).to eq(2)
    expect(rows.next_row).to be_nil
  end
end
