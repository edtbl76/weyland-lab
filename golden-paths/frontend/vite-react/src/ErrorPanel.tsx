// The v2 error envelope, rendered: its message, its code and the request id to quote when asking about it. B269.
import type { ApiError } from '../contract/api';

export function ErrorPanel({ error }: { error: ApiError }) {
  return (
    <div role="alert" className="error">
      <p>{error.body.message}</p>
      <p>
        <small>
          {error.body.code}
          {error.body.request_id && <> · request {error.body.request_id}</>}
        </small>
      </p>
    </div>
  );
}
