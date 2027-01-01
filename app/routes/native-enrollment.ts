import type { ActionFunctionArgs } from "react-router";
import { ZodError } from "zod";
import {
  authorizationHeaders,
  enrollNativePasskey,
} from "../server/native-auth";

export async function action({ request, params }: ActionFunctionArgs) {
  if (request.method !== "POST")
    return Response.json(
      { error: "Use POST for this operation" },
      { status: 405, headers: { ...authorizationHeaders, Allow: "POST" } },
    );
  try {
    return await enrollNativePasskey(request, params.flow!, params.step!);
  } catch (error) {
    if (error instanceof Response)
      return Response.json(
        { error: await error.text() },
        { status: error.status, headers: authorizationHeaders },
      );
    const message =
      error instanceof ZodError
        ? "Check your name and email address."
        : "Could not complete passkey setup. Please try again.";
    return Response.json(
      { error: message },
      { status: 400, headers: authorizationHeaders },
    );
  }
}
