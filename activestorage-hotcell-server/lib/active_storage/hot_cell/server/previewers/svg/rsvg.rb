# frozen_string_literal: true

require "active_storage/hot_cell/server/tool_operation"

module ActiveStorage
  module HotCell
    module Server
      module Previewers
        module Svg
          # Load this operation explicitly in cells that ship rsvg-convert. A preview never needs
          # the general-purpose image transformer to accept SVG.
          class Rsvg < ToolOperation
            operation "active_storage.previewers.svg.rsvg"
            limits deadline: 3, memory: 1024 * 1024**2, file_size: 16 * 1024**2, open_files: 64

            MAX_INPUT_BYTES = 1024**2

            def perform(inputs, outputs)
              refuse! "expected one SVG input and one PNG output" unless inputs.size == 1 && outputs.size == 1

              input = inputs.first.to_io
              output = outputs.first.to_io
              # Redirecting stdout preserves the caller's offset and any bytes beyond the new PNG.
              refuse! "expected an empty PNG output" unless output.pos.zero? && output.stat.size.zero?
              refuse! "expected the start of the SVG" unless input.pos.zero?
              raise UnreadableDocument, "SVG exceeds 1 MiB" if input.stat.size > MAX_INPUT_BYTES

              render input, output

              { format: "png", content_type: "image/png", bytes: produced!(output.stat.size, "rsvg-convert") }
            end

            private
              # run_tool closes stdin. Even a descriptor path gives librsvg a base URI for file
              # references, so pass the open file as stdin. Diagnostics can quote the document.
              def render(input, output)
                env = tool_environment("RAYON_NUM_THREADS" => "1")
                # This bounds the small exec'd renderer on Linux. The Ruby worker has its own,
                # much larger address space and keeps the cell's usual data limit.
                limits = { rlimit_cpu: 2 }
                limits[:rlimit_as] = 256 * 1024**2 if RUBY_PLATFORM.include?("linux")

                pid = Process.spawn(env, "rsvg-convert", "--format=png", unsetenv_others: true,
                                    in: input, out: output, err: File::NULL, **limits)
                _, status = Process.wait2(pid)
                raise "rsvg-convert terminated by signal #{status.termsig}" if status.signaled?
                raise UnreadableDocument, "rsvg-convert could not render SVG" unless status.success?
              end
          end
        end
      end
    end
  end
end
