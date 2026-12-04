// The v2 error envelope, rendered: its message, its code and the request id to quote when asking about it. It takes the
// envelope's plain body (not the ApiError class), since a server action's result must be serialisable. B269.
import type { ErrorBody } from '../contract/api';

export function ErrorPanel({ body }: { body: ErrorBody }) {
  return (
    <div role="alert" className="error">
      <p>{body.message}</p>
      <p>
        <small>
          {body.code}
          {body.request_id && <> · request {body.request_id}</>}
        </small>
      </p>
    </div>
  );
}
