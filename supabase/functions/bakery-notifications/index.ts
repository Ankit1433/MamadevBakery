import { dispatch } from "./handler.ts";

Deno.serve((request) => dispatch(request));
