///|
async test "a stereo pair survives restart, swaps channels, and dissolves on an atomic transfer" {
  let dir = @fs.tmpdir(prefix="moonplay-pair")
  defer @fs.rmdir(dir, recursive=true)
  let store = StateStore::open(dir + "/groups.json", None, None)
  defer store.close()
  let m = store.load(None, @transport.now_us())
  @async.with_task_group() <| group => {
    ignore(
      m.change(Create, { "id": "study", "members": ["a", "b"] }, None, group),
    )
    let pair : Json = { "left_speaker_id": "a", "right_speaker_id": "b" }
    ignore(m.change(Pair("study", "set"), pair, None, group))
    assert_eq(m.settings.get("a").unwrap().role, "left")
    assert_true(
      m.snapshot(0L)
      is {
        "groups": {
          "study": { "stereo_pair": { "left_speaker_id": "a", .. }, .. },
          ..
        },
        "speakers": { "a": { "online": false, "channel_role": "left", .. }, .. },
        ..
      },
    )
    ignore(m.change(Pair("study", "swap"), {}, None, group))
    let restored = store.load(None, 0L)
    assert_eq(restored.lookup("study").pair.unwrap().left_speaker_id, "b")
    assert_eq(restored.settings.get("a").unwrap().role, "right")
    let bad : Json = { "topology": { "default": ["a"], "study": ["a"] } }
    assert_true(
      (Some(m.change(Topology, bad, None, group)) catch { _ => None }) is None,
    )
    assert_eq(m.revision, 3L)
    ignore(
      m.change(
        Topology,
        { "topology": { "study": ["a"], "default": ["b"] } },
        None,
        group,
      ),
    )
    assert_true(m.lookup("study").pair is None)
    assert_eq(m.room_for("b").id, "default")
    for id in ["a", "b"] {
      assert_eq(m.settings.get(id).unwrap().role, "stereo")
    }
    group.return_immediately(())
  }
}

///|
test "only a trusted controller gets write authority" {
  let m = Multiroom::new(None, 0L)
  let hello : @core.Message = {
    kind: "client/hello",
    payload: {
      "supported_roles": ["player@v1", "metadata@v1", "controller@v1"],
    },
  }
  assert_eq(m.roles("dev", hello), ["player@v1", "metadata@v1"])
  m.trusted["dev"] = { name: "Device", trust_level: "native", }
  assert_eq(m.roles("dev", hello), ["player@v1", "controller@v1", "metadata@v1"])
}

///|
async test "manual roles report a broken pair and clearing it resets all its members" {
  let m = Multiroom::new(None, @transport.now_us())
  @async.with_task_group() <| group => {
    ignore(m.change(Members("default"), { "members": ["a", "b"] }, None, group))
    let pair : Json = { "left_speaker_id": "a", "right_speaker_id": "b" }
    ignore(m.change(Pair("default", "set"), pair, None, group))
    assert_true(
      m.snapshot(0L)
      is {
        "groups": {
          "default": {
            "stereo_pair": { "mode": "paired", "warnings": [], .. },
            ..
          },
          ..
        },
        ..
      },
    )
    ignore(m.change(SetRole("a"), { "channel_role": "right" }, None, group))
    assert_true(m.default_room.pair is None)
    assert_true(
      m.snapshot(0L)
      is {
        "groups": {
          "default": {
            "stereo_pair": {
              "mode": "misconfigured",
              "warnings": ["duplicate_right", "missing_left"],
              "left_speaker_id": Null,
              ..
            },
            ..
          },
          ..
        },
        ..
      },
    )
    ignore(m.change(Pair("default", "clear"), {}, None, group))
    for key in ["a", "b"] {
      assert_eq(m.settings.get(key).unwrap().role, "stereo")
    }
  }
}

///|
test "stale disconnect after a handoff cannot remove the new session" {
  let m = Multiroom::new(None, 0L)
  let old = Player::new({
    id: "s",
    name: "Old",
    capacity: 0,
    format: test_pcm(),
  })
  let current = Player::new({
    id: "s",
    name: "New",
    capacity: 0,
    format: test_pcm(),
  })
  m.default_room.players["s"] = current
  m.disconnect("s", old)
  assert_eq(m.player("s").unwrap().name, "New")
  m.disconnect("s", current)
  assert_true(m.player("s") is None)
}
