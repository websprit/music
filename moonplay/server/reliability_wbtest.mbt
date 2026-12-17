///|
async test "identical retries share the first commit and conflicting reuse is rejected" {
  let m = Multiroom::new(None, @transport.now_us())
  @async.with_task_group() <| group => {
    let cmd : Json = { "command": "volume_relative", "volume_relative": -5 }
    let jobs : Array[async () -> Int64] = []
    for _ in 0..<8 {
      jobs.push(() => {
        m.change(Transport("default"), cmd, Some(0L), group, key="one").0
      })
    }
    assert_eq(@async.all(jobs), Array::make(8, 1L))
    assert_eq(m.default_room.group_volume, Some(95))
    let reversed : Json = {
      "volume_relative": -5,
      "command": "volume_relative",
    }
    assert_eq(
      m.change(Transport("default"), reversed, Some(0L), group, key="one").0,
      1L,
    )
    assert_eq(m.default_room.group_volume, Some(95))
    assert_true(
      (Some(
        m.change(
          Transport("default"),
          { "command": "pause" },
          None,
          group,
          key="one",
        ),
      ) catch {
        KeyConflict => None
        err => raise err
      })
      is None,
    )
    assert_eq(m.revision, 1L)
  }
}

///|
async test "retrying a relative seek or mute toggle preserves the original reply and the newer state" {
  let source = Source::from_pcm({
    id: "retry",
    sample_rate: 48000,
    channels: 2,
    bit_depth: 16,
    frames: 480000L,
    read_at: (_, count) => Bytes::make(count * 4, 0),
  })
  let m = Multiroom::new(Some(source), @transport.now_us())
  let room = m.default_room
  @async.with_task_group() <| group => {
    let tx : Action = Transport("default")
    ignore(m.change(tx, { "command": "pause" }, Some(0L), group))
    let step : Json = { "command": "seek_relative", "position_ms": 1250 }
    let toggle : Json = { "command": "toggle_mute" }
    let seek = m.change(tx, step, Some(1L), group, key="step")
    let mute = m.change(tx, toggle, Some(2L), group, key="mute")
    assert_eq(room.timeline.position_ms(0L), 1250L)
    assert_eq(room.group_mute, Some(true))
    assert_eq(m.change(tx, step, Some(1L), group, key="step"), seek)
    assert_eq(m.change(tx, toggle, Some(2L), group, key="mute"), mute)
    assert_eq(m.revision, 3L)
    assert_eq(room.timeline.position_ms(0L), 1250L)
    assert_eq(room.group_mute, Some(true))
    ignore(m.change(tx, toggle, Some(3L), group, key="mute-again"))
    ignore(m.change(tx, step, Some(4L), group, key="step-again"))
    assert_eq(m.change(tx, step, None, group, key="step"), seek)
    assert_eq(m.change(tx, toggle, None, group, key="mute"), mute)
    assert_eq(m.revision, 5L)
    assert_eq(room.timeline.position_ms(0L), 2500L)
    assert_eq(room.group_mute, Some(false))
  }
}

///|
async test "command capability checks, durable settings and acknowledgement races" {
  let dir = @fs.tmpdir(prefix="moonplay-device")
  defer @fs.rmdir(dir, recursive=true)
  let store = StateStore::open(dir + "/state", None, None)
  defer store.close()
  let m = store.load(None, @transport.now_us())
  let hello : Hello = {
    id: "one",
    name: "One",
    capacity: 0,
    format: test_pcm(),
  }
  let p = Player::new(hello)
  p.supported = Some(["volume"])
  m.default_room.players["one"] = p
  let role : Json = { "command": "set_channel_role", "channel_role": "left" }
  @async.with_task_group() <| group => {
    assert_true(
      (Some(m.change(Speaker("one"), role, None, group)) catch {
        UnsupportedCommand => None
        err => raise err
      })
      is None,
    )
    assert_eq(p.role, "stereo")
    assert_true(p.out.try_get() is None)
    p.supported = None
    let cmds : Array[Json] = [
      role,
      { "command": "volume", "volume": 33 },
      { "command": "set_acoustic_delay", "acoustic_delay_us": 15000 },
    ]
    for cmd in cmds {
      ignore(m.change(Speaker("one"), cmd, None, group))
    }
  }
  let again = store.load(None, 0L)
  let other = Player::new(hello)
  again.restore_device("one", again.default_room, other, 10L)
  other.update_state(
    {
      kind: "client/state",
      payload: { "player": { "volume": 100, "acoustic_delay_us": 0 } },
    },
    now=11L,
  )
  assert_eq(other.role, "left")
  assert_eq(other.volume, 33)
  assert_eq(other.acoustic_delay_us, 15000)
  for _ in 0..<4 {
    assert_true(other.out.try_get() is Some(Text(_)))
  }
}

///|
test "IDs never alias another player after trimming" {
  for id in [" a ", "a ", "", "x".repeat(129), "a\nb"] {
    assert_true((Some(validated_id(id)) catch { _ => None }) is None)
  }
  assert_eq(validated_id("a"), "a")
}

///|
async test "app startup remains silent until a host chooses playback" {
  let mut port = 0
  run(on_ready=a => port = a.http.port(), await_stop=() => {
    let (_, body) = @http.get("http://127.0.0.1:\{port}/api/v1/snapshot")
    assert_true(
      body.json()
      is {
        "groups": {
          "default": {
            "playback_state": "stopped",
            "source": { "kind": "none", .. },
            ..
          },
          ..
        },
        ..
      },
    )
    let target = "http://127.0.0.1:\{port}/api/v1/groups/default"
    assert_eq(
      @http.post(target + "/control", "{\"command\":\"play\"}", headers={
        "Content-Type": "application/json",
      }).0.code,
      400,
    )
    assert_eq(
      @http.request(
        target,
        Patch,
        { "Content-Type": "application/json" },
        "{\"source\":{\"kind\":\"test-tone\",\"uri\":\"tone://440\"}}",
      ).0.code,
      200,
    )
  })
}
