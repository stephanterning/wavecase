import { appleAppID } from "../server/associated-domains";

export function loader() {
  const id = appleAppID();
  if (!id) throw new Response("Not found", { status: 404 });
  return Response.json(
    {
      applinks: {
        details: [
          {
            appIDs: [id],
            components: [
              { "/": "/s/*/status", exclude: true },
              { "/": "/*", "?": { preview: "1" }, exclude: true },
              { "/": "/s/*" },
              { "/": "/artists/*" },
              { "/": "/songwriter/*" },
              { "/": "/artist-invitations/*" },
              { "/": "/", "?": { invitation: "?*" } },
              { "/": "/", "?": { recovery: "?*" } },
            ],
          },
        ],
      },
      webcredentials: { apps: [id] },
    },
    { headers: { "Cache-Control": "public, max-age=3600" } },
  );
}
