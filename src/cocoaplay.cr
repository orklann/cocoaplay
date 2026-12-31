@[Link(ldflags: "-fobjc-arc -framework Foundation -framework AVFoundation #{__DIR__}/../ext/cocoaplay.m")]
lib Native
  type PcmStreamPlayer = Void*

  fun play_pcm(sample_rate : LibC::Double, channels : UInt32) : PcmStreamPlayer
  fun pcm_stream_write(player : PcmStreamPlayer, pcm_bytes : Void*, byte_count : LibC::SizeT) : LibC::SizeT
  fun pcm_stream_stop(player : PcmStreamPlayer)
end

module Cocoaplay
  VERSION = "0.1.0"

  class StreamPlayer
    @player : Native::PcmStreamPlayer

    def initialize(sample_rate : Float64, channels : UInt32)
      @player = Native.play_pcm(sample_rate, channels)
      raise "Failed to initialize PCM stream player" if @player.null?
    end

    def write(bytes : Bytes) : UInt64
      return 0_u64 if bytes.empty?
      Native.pcm_stream_write(@player, bytes.to_unsafe.as(Void*), bytes.size).to_u64
    end

    def stop : Nil
      return if @player.null?
      Native.pcm_stream_stop(@player)
      @player = Pointer(Void).null.as(Native::PcmStreamPlayer)
    end

    def finalize
      stop
    end
  end
end
