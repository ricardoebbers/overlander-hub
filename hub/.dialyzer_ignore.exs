# Tortoise311.publish/4's and publish_sync/4's @specs are written `[options]` with `options` bound in a
# `when` clause, which Dialyzer reads as "a list of the atom :options". Every call that
# passes real options therefore "breaks the contract". The call is correct at runtime
# (see the :mqtt-tagged test and the manual run in README.md).
[
  {"lib/hub/publisher/mqtt.ex", :call},
  {"lib/hub/publisher/mqtt.ex", :no_return}
]
