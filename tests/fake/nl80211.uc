// Stands in for the real module in tests/radio.uc and replays prepared answers.
let NL = { NL80211_CMD_GET_SURVEY: 1, NL80211_CMD_TRIGGER_SCAN: 2, NL80211_CMD_GET_SCAN: 3, NLM_F_DUMP: 0, NL80211_SCAN_FLAG_AP: 4 };
let request = (cmd) => cmd == 1 ? global.survey : cmd == 3 ? global.scan : true;
let listener = () => null;
export { NL as 'const', request, listener };
