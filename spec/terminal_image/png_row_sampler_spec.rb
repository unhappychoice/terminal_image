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

RSpec.describe TerminalImage.const_get(:PngPassAxis) do
  it 'maps only coordinates at the pass offset to consecutive indices' do
    axis = described_class.new(2, 2)

    expect((0..10).map { |source| axis.pass_index(source) }).to eq([nil, nil, 0, nil, nil, nil, 1, nil, nil, nil, 2])
  end

  it 'preserves every coordinate for a zero shift' do
    axis = described_class.new(0, 0)

    expect((0..4).map { |source| axis.pass_index(source) }).to eq([0, 1, 2, 3, 4])
  end
end

RSpec.describe TerminalImage.const_get(:PngPassRows) do
  let(:axis) { TerminalImage.const_get(:PngPassAxis) }

  it 'starts exhausted when no sampled row belongs to the pass' do
    rows = described_class.new(8, 4, axis.new(1, 0))

    expect(rows.next_row).to be_nil
    expect(rows.take_target(0)).to be_nil
  end

  it 'matches pass-local rows while preserving target indices across skipped samples' do
    rows = described_class.new(12, 4, axis.new(1, 1))

    expect(rows.next_row).to eq(0)
    expect(rows.take_target(0)).to eq(0)
    expect(rows.take_target(1)).to be_nil
    expect(rows.next_row).to eq(3)
    expect(rows.take_target(3)).to eq(2)
    expect(rows.next_row).to be_nil
  end
end
