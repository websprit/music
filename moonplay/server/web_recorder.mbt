///|
fn web_recorder() -> String {
  let content =
    #|class Capture extends AudioWorkletProcessor {
    #|  process(inputs) {
    #|    const mono=inputs[0]?.[0];
    #|    if(mono)this.port.postMessage(mono);
    #|    return true;
    #|  }
    #|}
    #|registerProcessor('capture',Capture);
  content
}
