# frozen_string_literal: true

# Each group needs only those above it as it loads.
require_relative "turborel/debug"
require_relative "turborel/error"
require_relative "turborel/failure"
require_relative "turborel/values"
require_relative "turborel/version"

require_relative "turborel/text"
require_relative "turborel/text/json"
require_relative "turborel/text/types"
require_relative "turborel/xml/nodes"

require_relative "turborel/protocol/frame"
require_relative "turborel/protocol/reader"
require_relative "turborel/protocol/tail"
require_relative "turborel/protocol/writer"

require_relative "turborel/protocol/json_binary"
require_relative "turborel/protocol/types"
require_relative "turborel/protocol/values"

require_relative "turborel/protocol/debug_fields"
require_relative "turborel/protocol/fields"
require_relative "turborel/protocol/json_decoder"
require_relative "turborel/protocol/value_reader"
require_relative "turborel/protocol/value_writer"

require_relative "turborel/protocol/capabilities"
require_relative "turborel/protocol/compression"
require_relative "turborel/protocol/end_point"
require_relative "turborel/protocol/replies"
require_relative "turborel/protocol/requests"
require_relative "turborel/protocol/scram"
require_relative "turborel/protocol/type_writer"

require_relative "turborel/client"
require_relative "turborel/client/offer"
require_relative "turborel/client/stream"
require_relative "turborel/client/target"
require_relative "turborel/client/timeouts"
require_relative "turborel/client/tls"

require_relative "turborel/client/canceller"
require_relative "turborel/client/copy"
require_relative "turborel/client/cursors_kept"
require_relative "turborel/client/debugging"
require_relative "turborel/client/export"
require_relative "turborel/client/identity"
require_relative "turborel/client/key_cache"
require_relative "turborel/client/lob_streams"
require_relative "turborel/client/lobs"
require_relative "turborel/client/mechanisms"
require_relative "turborel/client/outcomes"
require_relative "turborel/client/pipeline"
require_relative "turborel/client/scrolling"
require_relative "turborel/client/session"
require_relative "turborel/client/statements"
require_relative "turborel/client/transport"
require_relative "turborel/client/wire"

require_relative "turborel/client/connection"

require_relative "turborel/client/settings/options"
require_relative "turborel/client/settings/sources"

require_relative "turborel/client/settings"

require_relative "turborel/client/agent"
require_relative "turborel/client/connection_statement"
require_relative "turborel/client/failover"
require_relative "turborel/client/pool"
require_relative "turborel/client/scram"

require_relative "turborel/api/connection"
require_relative "turborel/api/result"
require_relative "turborel/api/scroll_cursor"

require_relative "turborel/import"
require_relative "turborel/import/assign"
require_relative "turborel/import/copied"
require_relative "turborel/import/delimited"
require_relative "turborel/import/names"
require_relative "turborel/import/run"

# The Ruby driver for turborel, a relational database system. It speaks
# turborel's native protocol, version 1, itself, in Ruby alone, with no
# native extension and no client library beneath it (RULES.md D1).
#
# What it offers is a plain API of its own: a connection, its statements
# run with or without parameters, prepared statements, results and
# transactions; and an ActiveRecord adapter beside it, under its own
# require path (RULES.md D2). Beneath them are the low-level client,
# Turborel::Client, and the protocol's codec.
module Turborel
end

require_relative "turborel/registration"
