# frozen_string_literal: true

require "test_helper"

class SvgPreviewerTest < ActiveStorageHotCellTest
  OPERATION = "active_storage.previewers.svg.rsvg"
  LOAD_SVG = -> { require "active_storage/hot_cell/server/previewers/svg/rsvg" }

  def test_a_cell_must_opt_in_to_rendering_svg
    Cell.boot do |cell|
      assert_failed "unsupported", cell.call(OPERATION)
    end
  end

  def test_a_missing_output_is_a_caller_error
    Cell.boot(operations: LOAD_SVG) do |cell|
      assert_failed "invalid", cell.call(OPERATION, inputs: [ fixture("icon.svg") ])
    end
  end

  def test_the_renderer_requires_fresh_descriptors
    Cell.boot(operations: LOAD_SVG) do |cell|
      with_output(".png") do |destination|
        File.open(fixture("icon.svg"), "rb") do |input|
          input.read(1)
          assert_failed "invalid", preview_into(cell, input, destination)

          input.rewind
          File.write(destination, "previous contents")
          assert_failed "invalid", preview_into(cell, input, destination)
          assert_equal "previous contents", File.read(destination)
        end
      end
    end
  end

  def test_the_same_svg_the_image_transformer_refuses_gets_a_png_preview
    Cell.boot(operations: LOAD_SVG) do |cell|
      with_output(".png") do |destination|
        response = assert_ok cell.call(OPERATION, inputs: [ fixture("icon.svg") ], outputs: [ destination ])

        assert_equal({ format: "png", content_type: "image/png", bytes: File.size(destination) }, response.result)
        assert_equal({ width: 60, height: 40, format: "PNG", frames: 1 }, identify(destination))
      end
    end
  end

  # Given a filename, the same renderer fills the rectangle with the adjacent image. The cell
  # supplies no base URI, so every pixel that would have come from that file stays transparent.
  def test_a_reference_to_a_neighboring_file_has_no_base_uri
    Dir.mktmpdir do |directory|
      source = File.join(directory, "drawing.svg")
      FileUtils.cp fixture("colour.png"), directory
      File.write(source, <<~SVG)
        <svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" width="60" height="40">
          <image xlink:href="colour.png" width="60" height="40"/>
        </svg>
      SVG

      with_output(".png") do |destination|
        assert system("rsvg-convert", source, out: destination)
        assert opaque?(destination), "the file reference should resolve when the renderer has a filename"

        Cell.boot(operations: LOAD_SVG) do |cell|
          assert_ok cell.call(OPERATION, inputs: [ source ], outputs: [ destination ])
          refute opaque?(destination), "the cell loaded an external image"
        end
      end
    end
  end

  def test_a_malformed_svg_is_unreadable_without_disclosing_the_document
    Cell.boot(operations: LOAD_SVG) do |cell|
      with_output(".svg") do |source|
        File.write(source, "<svg><confidential></svg>")
        with_output(".png") do |destination|
          failure = assert_failed "unreadable", cell.call(OPERATION, inputs: [ source ], outputs: [ destination ])

          assert_predicate failure, :permanent?
          refute_includes failure.message, "confidential"
        end
      end
    end
  end

  def test_the_input_limit_applies_even_to_a_valid_svg
    Cell.boot(operations: LOAD_SVG) do |cell|
      with_output(".svg") do |source|
        File.write(source, File.read(fixture("icon.svg")).ljust(1024**2))
        with_output(".png") do |destination|
          assert_ok cell.call(OPERATION, inputs: [ source ], outputs: [ destination ])

          File.write(source, " ", mode: "a")
          assert_failed "unreadable", cell.call(OPERATION, inputs: [ source ], outputs: [ destination ])
          assert_empty File.binread(destination)
        end
      end
    end
  end

  def test_a_missing_converter_is_a_transient_failure
    without_converter = lambda do
      LOAD_SVG.call
      ENV["PATH"] = ""
    end
    Cell.boot(operations: without_converter) do |cell|
      with_output(".png") do |destination|
        failure = assert_failed "failed", cell.call(OPERATION, inputs: [ fixture("icon.svg") ], outputs: [ destination ])

        refute_predicate failure, :permanent?
      end
    end
  end

  def test_the_renderer_receives_only_its_declared_environment
    assert_equal %w[ unset 1 ], renderer_reports(<<~'SH')
      printf '%s\n' "${HOTCELL_SVG_TEST_CANARY-unset}" "${RAYON_NUM_THREADS-unset}"
    SH
  end

  def test_the_renderer_has_two_seconds_of_cpu_time
    assert_equal %w[ 2 2 ], renderer_reports(<<~SH)
      ulimit -St
      ulimit -Ht
    SH
  end

  def test_the_renderer_has_256_mib_of_address_space_on_linux
    skip "the renderer's address space is bounded on Linux" unless RUBY_PLATFORM.include?("linux")

    limit_in_kib = (256 * 1024).to_s
    assert_equal [ limit_in_kib, limit_in_kib ], renderer_reports(<<~SH)
      ulimit -Sv
      ulimit -Hv
    SH
  end

  private
    # This operation spawns its own tool, bypassing run_tool. Let a stand-in report what
    # reached the child through stdout, where the renderer would have written a PNG.
    # The shell can report both soft and hard limits without exhausting either resource.
    def renderer_reports(script)
      Dir.mktmpdir do |directory|
        tool = File.join(directory, "rsvg-convert")
        File.write(tool, "#!/bin/sh\nset -eu\n#{script}")
        File.chmod(0o700, tool)

        load_probe = lambda do
          LOAD_SVG.call
          HotCell::Registry.lookup(OPERATION).before_worker_boot do
            ENV["HOTCELL_SVG_TEST_CANARY"] = "worker"
            ENV["PATH"] = directory
          end
        end

        with_output do |destination|
          Cell.boot(operations: load_probe) do |cell|
            assert_ok cell.call(OPERATION, inputs: [ fixture("icon.svg") ], outputs: [ destination ])
          end
          File.readlines(destination, chomp: true)
        end
      end
    end

    # Cell#call reopens inputs at offset zero and truncates outputs.
    def preview_into(cell, input, destination)
      File.open(destination, File::WRONLY) do |output|
        cell.connect do |connection|
          request = HotCell::Request.new(op: OPERATION, inputs: 1, outputs: 1, payload: {})
          connection.send_message request.to_line, descriptors: [ HotCell::Input.new(input), HotCell::Output.new(output) ]
          cell.answer(connection)
        end
      end
    end

    def opaque?(path)
      opaque = IO.popen([ *IDENTIFY, "-format", "%[opaque]", path ], &:read)
      assert_predicate $?, :success?
      opaque.casecmp?("true")
    end
end
