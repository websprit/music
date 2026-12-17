///|
fn tiny_clip() -> PcmSource {
  let pcm = b"\x00\x80\xff\x7f\x00\x00"
  {
    id: "track-1",
    sample_rate: 48000,
    channels: 1,
    bit_depth: 16,
    frames: 3L,
    read_at: (first, count) => {
      pcm[first.to_int() * 2:(first.to_int() + count) * 2].to_owned()
    },
  }
}

///|
async test "host clips loop at frame boundaries with at most two reads per room" {
  let clip = tiny_clip()
  let calls : Array[(Int64, Int32)] = []
  let source = Source::from_pcm({
    ..clip,
    read_at: (first, count) => {
      calls.push((first, count))
      (clip.read_at)(first, count)
    },
  })
  defer source.close()
  let first = (source.reader)()
  let other = (source.reader)()
  let data = first(1L)
  assert_eq(calls, [(1L, 2), (0L, 1)])
  assert_eq(data.length(), 1920)
  for i in 0..<960 {
    let expected = [8388352, 0, -8388608][i % 3]
    assert_eq(data[i * 2], expected)
    assert_eq(data[i * 2 + 1], expected)
  }
  assert_eq(other(0L)[0], -8388608)
  assert_eq(calls[2], (0L, 3))
}

///|
async test "invalid clip metadata and incomplete, oversized or failed PCM reads are caught" {
  let clip = tiny_clip()
  for
    invalid in [
      { ..clip, id: " ", },
      { ..clip, id: "\n", },
      { ..clip, sample_rate: 0, },
      { ..clip, channels: 0, },
      { ..clip, channels: 9, },
      { ..clip, bit_depth: 8, },
      { ..clip, frames: 0L, },
      { ..clip, frames: 68719476736L, },
    ] {
    assert_true((Some(Source::from_pcm(invalid)) catch { _ => None }) is None)
  }
  for size in [-1, 0, 3, 5, 6] {
    let source = Source::from_pcm({
      ..clip,
      read_at: (first, count) => {
        if size == -1 {
          fail("read error")
        }
        Bytes::make(if first == 0L { size } else { 2 * count }, 0)
      },
    })
    let read = (source.reader)()
    assert_true((Some(read(2L)) catch { _ => None }) is None)
  }
}

///|
async test "a replacement app clip keeps rooms, drops old positions and never publishes host IDs" {
  let dir = @fs.tmpdir(prefix="moonplay-app")
  defer @fs.rmdir(dir, recursive=true)
  let path = dir + "/rooms.json"
  let clip = tiny_clip()
  let input = Some(Source::from_pcm(clip))
  {
    let store = StateStore::open(path, None, input)
    defer store.close()
    let m = store.load(input, 0L)
    let spec : Map[String, Json] = {
      "id": "two",
      "source": { "kind": "pcm", "uri": "app" },
    }
    let group = m.create_group(spec, 0L)
    assert_true(
      group.group_snapshot(0L)
      is { "source": { "kind": "pcm", "uri": "app", .. }, .. },
    )
    assert_false(m.snapshot(0L).stringify().contains(clip.id))
    let bad : Map[String, Json] = {
      "id": "three",
      "source": { "kind": "file", "uri": "local" },
    }
    assert_true((Some(m.create_group(bad, 0L)) catch { _ => None }) is None)
    group.timeline.first_frame = 2L
    store.save(m, 0L)
    let next = store.load(input, 0L)
    assert_true(next.lookup("two").app_input)
  }
  let other = Some(Source::from_pcm({ ..clip, id: "another-track", }))
  let store = StateStore::open(path, None, other)
  defer store.close()
  let restored = store.load(other, 0L)
  assert_true(restored.lookup("two").app_input)
  assert_eq(restored.lookup("two").timeline.first_frame, 0L)
}

///|
async test "validation and bind errors occur before any ready notification" {
  let mut count = 0
  let ready : (Listening) -> Unit raise = _ => count += 1
  async fn stop() -> Unit {
    @async.sleep(1)
  }
  assert_true(
    (Some(run(port=65536, on_ready=ready, await_stop=stop)) catch { _ => None })
    is None,
  )
  assert_true(
    (Some(run(udp_port=-1, on_ready=ready, await_stop=stop)) catch {
      _ => None
    })
    is None,
  )
  assert_true(
    (Some(run(bind_ip="0.0.0.0", on_ready=ready, await_stop=stop)) catch {
      _ => None
    })
    is None,
  )
  assert_true(
    (Some(run(name=" ", on_ready=ready, await_stop=stop)) catch { _ => None })
    is None,
  )
  assert_true(
    (Some(run(discovery_name="a.b", on_ready=ready, await_stop=stop)) catch {
      _ => None
    })
    is None,
  )
  assert_true(
    (Some(
      run(
        source_path="unused",
        pcm=tiny_clip(),
        on_ready=ready,
        await_stop=stop,
      ),
    ) catch {
      _ => None
    })
    is None,
  )
  let busy = @socket.UdpServer(@socket.Addr::parse("127.0.0.1:0"))
  defer busy.close()
  assert_true(
    (Some(run(udp_port=busy.addr.port(), on_ready=ready, await_stop=stop)) catch {
      _ => None
    })
    is None,
  )
  assert_eq(count, 0)
}

///|
test "host supplies stable device identity and display name" {
  let hello = greeting(2345, "example-id", "我的手机")
  assert_true(
    hello.payload
    is {
      "server_id": "example-id",
      "name": "我的手机",
      "udp_sync_port": 2345,
      ..
    },
  )
  assert_true((Some(greeting(1, "", "App")) catch { _ => None }) is None)
  assert_true((Some(greeting(1, "id", "\n")) catch { _ => None }) is None)
}

///|
async test "a second sender cannot share the same active HTTP listener" {
  let mut port = 0
  let mut second_ready = false
  @async.with_timeout(2000, () => {
    run(on_ready=addr => port = addr.http.port(), await_stop=() => {
      let second = Some(
        run(port~, on_ready=_ => second_ready = true, await_stop=() => {
          @async.sleep(5)
        }),
      ) catch {
        _ => None
      }
      assert_true(second is None)
    })
  })
  assert_false(second_ready)
  assert_true(port > 0)
}
