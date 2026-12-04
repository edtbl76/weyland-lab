import '@testing-library/jest-dom';
import { TextDecoder, TextEncoder } from 'node:util';

// Jest 29's jsdom environment has no TextEncoder / TextDecoder, which react-router 8 uses; Node's own are the same API.
Object.assign(globalThis, { TextEncoder, TextDecoder });
