/// An example: paste into the Create event of an object in your first room
/// (or the room's creation code). Put your own publishable key in
/// ingestKey; with no key the SDK is inert and every call is a no-op.

ravensight_init({
	ingestKey: "",          // "gt_live_..." from your Ravensight game settings
	optional: true,          // no warning while the key is empty
	gameVersion: "1.0.0",
	debug: true
});

ravensight_on("status_changed", function(_reason) {
	show_debug_message("Ravensight status: " + (is_undefined(_reason) ? "ready" : _reason));
});

ravensight_progression("start", "forest_1");
ravensight_track("level_start", { level: "forest_1", rs_kind: "level_start" });

// Remote config with a fallback.
global.player_speed = ravensight_get_config("player_speed", 3);

// After your game's own sign-in, a random id stored with the account (never
// an email, a name or a sequential key); on sign-out, reset it.
// ravensight_identify(account_analytics_id);
// ravensight_reset_identity();

// An "Analytics" switch in your settings screen: the choice is saved.
// ravensight_set_tracking_enabled(!ravensight_is_tracking_enabled());

// Quit through the SDK so the last events can leave (at most 1.5 s).
// ravensight_quit();
