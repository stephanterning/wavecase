import { useState, type FormEvent } from "react";
import { startRegistration } from "@simplewebauthn/browser";
import {
  Form,
  useLoaderData,
  type ActionFunctionArgs,
  type LoaderFunctionArgs,
} from "react-router";
import {
  authorizationHeaders,
  authorizeNative,
  browserAuthorization,
} from "../server/native-auth";

export const meta = () => [{ title: "Continue to Wavecase" }];
export const headers = () => authorizationHeaders;

export function loader({ request, params }: LoaderFunctionArgs) {
  return browserAuthorization(request, params.flow!);
}

export function action({ request, params }: ActionFunctionArgs) {
  if (request.method !== "POST")
    throw new Response("Use POST for this operation", { status: 405 });
  return authorizeNative(request, params.flow!);
}

function SwitchAccount({ path }: { path: string }) {
  return (
    <Form method="post" action="/logout">
      <input type="hidden" name="returnTo" value={path} />
      <button className="secondary">Use another account</button>
    </Form>
  );
}

type Authorization = Exclude<
  Awaited<ReturnType<typeof browserAuthorization>>,
  Response
>;

function Enrollment({
  data,
}: {
  data: Exclude<Authorization, { kind: "continue" }>;
}) {
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const register = data.kind === "register";
  const recover = data.kind === "recover";
  const needsSwitch = register ? data.signedIn : !recover && data.wrongAccount;
  const title = register
    ? data.setup
      ? "Set up Wavecase"
      : "Create your account"
    : recover
      ? "Recover your account"
      : "Add a passkey";

  async function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    setBusy(true);
    setError("");
    const form = new FormData(event.currentTarget);
    async function post(step: "options" | "verify", body: unknown) {
      const response = await fetch(`${data.path}/passkey/${step}`, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify(body),
      });
      const result = await response.json();
      if (!response.ok) throw new Error(result.error);
      return result;
    }
    try {
      const options = await post(
        "options",
        register
          ? {
              name: form.get("name"),
              email: form.get("email"),
              open: form.has("open"),
            }
          : {},
      );
      await post("verify", await startRegistration({ optionsJSON: options }));
      window.location.replace(data.path);
    } catch (failure) {
      setError(
        failure instanceof Error ? failure.message : "Please try again.",
      );
      setBusy(false);
    }
  }

  return (
    <section className="welcome">
      <h1>{title}</h1>
      {!register && (
        <p>
          <strong>{data.account.name}</strong> ({data.account.email})
        </p>
      )}
      {needsSwitch ? (
        <>
          <p>
            {register
              ? "Sign out before creating a new Wavecase account."
              : "Choose the same account you use in the Wavecase app."}
          </p>
          <SwitchAccount path={data.path} />
        </>
      ) : (
        <form className="panel" onSubmit={submit}>
          {register && (
            <>
              <label>
                Display name
                <input
                  name="name"
                  autoComplete="name"
                  maxLength={100}
                  required
                />
              </label>
              <label>
                Email
                <input
                  name="email"
                  type="email"
                  autoComplete="email"
                  maxLength={254}
                  required
                />
              </label>
              {data.setup && (
                <label className="check">
                  <input name="open" type="checkbox" />
                  Allow open registration
                </label>
              )}
            </>
          )}
          {recover && (
            <p>
              The new passkey replaces all your previous passkeys and ends your
              existing sessions.
            </p>
          )}
          <button className="button-primary" disabled={busy}>
            {busy
              ? "Waiting for your passkey…"
              : recover
                ? "Replace passkeys"
                : register
                  ? "Create account with passkey"
                  : "Add a passkey"}
          </button>
          {error && <p role="alert">{error}</p>}
        </form>
      )}
    </section>
  );
}

export default function NativeAuthorization() {
  const data = useLoaderData<typeof loader>();
  if (data.kind !== "continue") return <Enrollment data={data} />;
  const { account, confirmation, path, switchAllowed } = data;
  return (
    <section className="welcome">
      <h1>Continue to Wavecase</h1>
      <p>
        Sign in to the Wavecase app as <strong>{account.name}</strong> (
        {account.email}).
      </p>
      <div className="welcome-actions">
        <form method="post" action={path}>
          <input type="hidden" name="confirmation" value={confirmation} />
          <button className="button-primary">Continue to app</button>
        </form>
        {switchAllowed && <SwitchAccount path={path} />}
      </div>
    </section>
  );
}
