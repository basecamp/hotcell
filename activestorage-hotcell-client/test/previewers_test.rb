# frozen_string_literal: true

require "test_helper"

class PreviewersTest < ActiveStorageHotCellClientTest
  # The whole chain, because the memo behind these predicates is a class-level instance variable and those are
  # not inherited.
  MUPDF = [ ActiveStorage::HotCell::Client::Previewers::Pdf::Mutool, ActiveStorage::Previewer::MuPDFPreviewer ].freeze
  FFMPEG = [ ActiveStorage::HotCell::Client::Previewers::Video::Ffmpeg, ActiveStorage::Previewer::VideoPreviewer ].freeze
  POPPLER = [ ActiveStorage::HotCell::Client::Previewers::Pdf::Poppler,
              ActiveStorage::Previewer::PopplerPDFPreviewer ].freeze

  # The reason these classes exist as much as the sandboxing is. The built-in accept? shells out with `system`
  # from inside a web request to find out whether the binary is there — and the whole point of a cell is that it
  # is not. Once mutool and ffmpeg leave the application image both answer false, previewable? goes false with
  # them, and previews stop existing. No exception, no alert, nothing in a log.
  def test_accept_does_not_care_whether_the_binary_is_installed
    with_binary_missing MUPDF, :@mutool_exists do
      assert ActiveStorage::HotCell::Client::Previewers::Pdf::Mutool.accept?(Blob.new(fixture("sample.pdf")))
    end

    with_binary_missing FFMPEG, :@ffmpeg_exists do
      assert ActiveStorage::HotCell::Client::Previewers::Video::Ffmpeg.accept?(Blob.new(fixture("sample.mp4")))
    end
  end

  # The premise, so the test above cannot pass for the wrong reason: the built-in ones do go false, which is
  # exactly what happens to an application the moment it takes the tools out of its image.
  def test_the_built_in_previewers_do_go_false_without_their_binaries
    with_binary_missing MUPDF, :@mutool_exists do
      refute ActiveStorage::Previewer::MuPDFPreviewer.accept?(Blob.new(fixture("sample.pdf")))
    end

    with_binary_missing FFMPEG, :@ffmpeg_exists do
      refute ActiveStorage::Previewer::VideoPreviewer.accept?(Blob.new(fixture("sample.mp4")))
    end
  end

  # Using Rails' own content-type check rather than restating the list is what stops the accepted set drifting
  # away from the one Rails ships.
  def test_the_accepted_content_types_are_the_ones_rails_accepts
    refute ActiveStorage::HotCell::Client::Previewers::Pdf::Mutool.accept?(Blob.new(fixture("colour.png")))
    refute ActiveStorage::HotCell::Client::Previewers::Pdf::Poppler.accept?(Blob.new(fixture("colour.png")))
    refute ActiveStorage::HotCell::Client::Previewers::Video::Ffmpeg.accept?(Blob.new(fixture("sample.pdf")))
    assert ActiveStorage::HotCell::Client::Previewers::Video::Ffmpeg.accept?(Blob.new(fixture("sample.mp4")))
  end

  def test_a_pdf_preview_yields_what_rails_yields
    with_cell do
      preview ActiveStorage::HotCell::Client::Previewers::Pdf::Mutool, "sample.pdf" do |attachable|
        assert_equal "image/png", attachable[:content_type]
        assert_equal "sample.png", attachable[:filename]
        assert_equal "PNG", identify(attachable[:io].path)[:format]
      end
    end
  end

  def test_the_poppler_previewer_accepts_pdfs_without_probing_for_pdftoppm
    with_binary_missing POPPLER, :@pdftoppm_exists do
      assert ActiveStorage::HotCell::Client::Previewers::Pdf::Poppler.accept?(Blob.new(fixture("sample.pdf")))
      refute ActiveStorage::Previewer::PopplerPDFPreviewer.accept?(Blob.new(fixture("sample.pdf")))
    end
  end

  def test_a_poppler_pdf_preview_yields_what_rails_yields
    with_cell do
      preview ActiveStorage::HotCell::Client::Previewers::Pdf::Poppler, "sample.pdf" do |attachable|
        assert_equal "image/png", attachable[:content_type]
        assert_equal "sample.png", attachable[:filename]
        assert_equal "PNG", identify(attachable[:io].path)[:format]
      end
    end
  end

  # Rails' video previewer yields image/jpeg, so this does too. A preview that changed the attached blob's
  # content type would not be a replacement for it.
  def test_a_video_preview_yields_what_rails_yields
    with_cell do
      preview ActiveStorage::HotCell::Client::Previewers::Video::Ffmpeg, "sample.mp4" do |attachable|
        assert_equal "image/jpeg", attachable[:content_type]
        assert_equal "sample.jpg", attachable[:filename]
        assert_equal({ width: 64, height: 48, format: "JPEG", frames: 1 }, identify(attachable[:io].path))
      end
    end
  end

  # `config.active_storage.video_preview_input_arguments` is a shell string an application sets for the
  # in-process previewer, and it must mean the same thing here: split the way Rails splits it, carried in the
  # request, and spliced by the cell before `-i`. Excluding the fixture's own codec is the proof, because a
  # whitelist that never reached ffmpeg would leave the preview yielding a JPEG as it does above.
  def test_video_preview_input_arguments_reach_the_cell_split_the_way_rails_splits_them
    with_video_preview_input_arguments "-codec_whitelist aac" do
      with_cell do
        assert_raises Unprocessable do
          preview(ActiveStorage::HotCell::Client::Previewers::Video::Ffmpeg, "sample.mp4") { flunk "should not have yielded" }
        end
      end
    end
  end

  # Rails raises ActiveStorage::PreviewError for a file in a format outside
  # `config.active_storage.ffmpeg_allowed_formats`. Here the cell answers `unreadable`, so the client raises
  # the permanent class, which an application can set to ActiveStorage::PreviewError.
  def test_a_video_in_a_format_outside_the_allowed_formats_raises_the_permanent_class
    with_cell do
      assert_raises Unprocessable do
        preview(ActiveStorage::HotCell::Client::Previewers::Video::Ffmpeg, "sample.mxf") { flunk "should not have yielded" }
      end
    end
  end

  def test_the_default_allowed_formats_are_not_sent
    [ ActiveStorage.ffmpeg_allowed_formats, ActiveStorage.ffmpeg_allowed_formats.join(",") ].each do |default|
      transport = with_canned_response failed("unreadable")

      with_active_storage_setting :ffmpeg_allowed_formats, default do
        assert_raises Unprocessable do
          preview(ActiveStorage::HotCell::Client::Previewers::Video::Ffmpeg, "sample.mp4") { flunk "should not have yielded" }
        end
      end

      refute JSON.parse(transport.lines.last).fetch("payload", {}).key?("formats"), "sent #{default.inspect}"
    end
  end

  def test_allowed_formats_reach_the_cell
    with_active_storage_setting :ffmpeg_allowed_formats, %w[ mxf ] do
      with_cell do
        preview ActiveStorage::HotCell::Client::Previewers::Video::Ffmpeg, "sample.mxf" do |attachable|
          assert_equal "JPEG", identify(attachable[:io].path)[:format]
        end
      end
    end
  end

  def test_nil_allowed_formats_let_the_cell_open_any_format
    with_active_storage_setting :ffmpeg_allowed_formats, nil do
      with_cell do
        preview ActiveStorage::HotCell::Client::Previewers::Video::Ffmpeg, "sample.mxf" do |attachable|
          assert_equal "JPEG", identify(attachable[:io].path)[:format]
        end
      end
    end
  end

  def test_options_are_passed_through_to_the_attachable
    with_cell do
      preview ActiveStorage::HotCell::Client::Previewers::Pdf::Mutool, "sample.pdf", service_name: "somewhere" do |attachable|
        assert_equal "somewhere", attachable[:service_name]
      end
    end
  end

  def test_an_undecodable_document_raises_the_permanent_class
    with_cell do
      assert_raises Unprocessable do
        preview(ActiveStorage::HotCell::Client::Previewers::Pdf::Mutool, "broken.pdf") { flunk "should not have yielded" }
      end
    end
  end

  private
    # The assertions run inside the block, because the io is a Tempfile that is closed and unlinked as soon as
    # the previewer's own block returns — which is the contract, and which a check made afterwards would be
    # reading a deleted file for.
    def preview(previewer, name, **options, &assertions)
      yielded = false
      previewer.new(Blob.new(fixture(name))).preview(**options) do |**attachable|
        yielded = true
        assertions.call attachable
      end

      assert yielded, "the previewer never yielded"
    end
end
