import type { ActionFunctionArgs } from "react-router";
import { authorizationHeaders, nativeAuth } from "../server/native-auth";

export function loader() {
  return Response.json(
    { error: "Use POST for this operation" },
    { status: 405, headers: { ...authorizationHeaders, Allow: "POST" } },
  );
}

export async function action({ request, params }: ActionFunctionArgs) {
  if (request.method !== "POST") return loader();
  try {
    return await nativeAuth(request, params.operation!);
  } catch (error) {
    if (!(error instanceof Response)) throw error;
    return Response.json(
      { error: await error.text() },
      { status: error.status, headers: authorizationHeaders },
    );
  }
}
