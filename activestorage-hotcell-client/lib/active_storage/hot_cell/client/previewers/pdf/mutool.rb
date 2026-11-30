# frozen_string_literal: true

require "active_storage/previewer/mupdf_previewer"

require "active_storage/hot_cell/client/previewers/previewing"
require "active_storage/hot_cell/client/previewers/pdf"

module ActiveStorage
  module HotCell
    module Client
      module Previewers
        module Pdf
          # What Rails configures in `config.active_storage.previewers`, replacing MuPDFPreviewer.
          class Mutool < ActiveStorage::Previewer::MuPDFPreviewer
            include Previewing

            self.client = Operations::Previewers::Pdf::Mutool

            # The superclass's accept? checks the content type and calls this probe. Only the probe has to change:
            # inheriting the check keeps the accepted set the one Rails ships, under every Rails version.
            def self.mutool_exists?
              true
            end
          end
        end
      end
    end
  end
end
