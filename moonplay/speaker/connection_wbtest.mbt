///|
test "discovery never sends a credential to an arbitrary service or switches public IDs" {
  let a : @discovery.Endpoint = {
    host: "127.0.0.1",
    port: 6000,
    path: @core.WS_PATH,
    name: "Office",
    server_id: Some("alpha"),
    auth: "none",
  }
  let b = {
    ..a,
    host: "127.0.0.2",
    name: "Main room",
    server_id: Some("beta"),
  }
  let auto : AutoDiscovery = {
    interface_ip: () => "127.0.0.1",
    name_filter: None,
    server_id: None,
    accept: None,
  }
  assert_eq(auto.select([b, a], Some("alpha"), false).host, a.host)
  assert_true(
    (Some(auto.select([b, a], None, false)) catch { _ => None }) is None,
  )
  assert_true(
    (Some(auto.select([b], Some("alpha"), false)) catch { _ => None }) is None,
  )
  let named = { ..auto, name_filter: Some("room"), }
  assert_eq(named.select([a, b], None, false).host, b.host)
  let secured = { ..a, auth: "bearer", }
  let fake = { ..secured, port: 6001, }
  assert_true(
    (Some(auto.select([secured], None, true)) catch { _ => None }) is None,
  )
  let pinned = {
    ..auto,
    accept: Some(ep => ep.host == "127.0.0.1" && ep.port == 6000),
  }
  assert_eq(pinned.select([fake, secured], None, true).port, 6000)
  assert_true(
    (Some(pinned.select([a], None, true)) catch { _ => None }) is None,
  )
  assert_true(
    (Some(pinned.select([fake], None, true)) catch { _ => None }) is None,
  )
}

///|
async test "speaker stores calibration and public sender only, rejecting invalid and unrelated state" {
  let dir = @fs.tmpdir(prefix="moonplay-speaker-state-")
  defer @fs.rmdir(dir, recursive=true)
  let path = dir + "/state.json"
  let eq : Json = { "bands": [{ "freq_hz": 100, "q": 1, "gain_db": -3 }] }
  {
    let p = Player::new()
    let store = SpeakerStore::open(path, "kitchen", p)
    defer store.close()
    p.output.command(ChannelRole("left"), 0)
    p.output.command(AcousticDelay(17750), 0)
    p.configure_eq(eq, 48000)
    store.save(p)
    assert_false(@fs.exists(path))
    p.last_sender = Some("studio")
    store.save(p)
    store.save(p)
    assert_true(
      (Some(SpeakerStore::open(path, "kitchen", Player::new())) catch {
        _ => None
      })
      is None,
    )
  }
  {
    let p = Player::new()
    let store = SpeakerStore::open(path, "kitchen", p)
    defer store.close()
    assert_eq(p.last_sender, Some("studio"))
    assert_eq(p.output.acoustic_delay_us, 17750)
    assert_eq(p.room_eq, eq)
    assert_eq(p.output.role, "stereo")
    assert_false(@fs.read_file(path).text().contains("left"))
  }
  assert_true(
    (Some(SpeakerStore::open(path, "other", Player::new())) catch { _ => None })
    is None,
  )
  @fs.write_file(path, "{}")
  assert_true(
    (Some(SpeakerStore::open(path, "kitchen", Player::new())) catch {
      _ => None
    })
    is None,
  )
  assert_eq(@fs.read_file(path).text(), "{}")
}
