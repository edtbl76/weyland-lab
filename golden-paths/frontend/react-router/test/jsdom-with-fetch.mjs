// A jest environment for the route-component tests (B269): jsdom, plus Node's own Fetch API classes. React Router's data
// router builds a Request (with an AbortSignal) for every loader call, and Jest 29's jsdom has no Request, Response or
// Headers. The AbortController comes from Node too: Node's Request rejects another realm's AbortSignal.
import jsdomEnvironment from 'jest-environment-jsdom'; // a CommonJS package: imported whole

const { TestEnvironment } = jsdomEnvironment;

const FROM_NODE = ['Request', 'Response', 'Headers', 'fetch', 'AbortController', 'AbortSignal', 'ReadableStream', 'TextEncoder', 'TextDecoder'];

class JsdomWithFetch extends TestEnvironment {
  constructor(...args) {
    super(...args);
    for (const name of FROM_NODE) this.global[name] = globalThis[name];
  }
}

export default JsdomWithFetch;
