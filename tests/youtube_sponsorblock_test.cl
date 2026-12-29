// SPDX-License-Identifier: Apache-2.0
// Unit tests for Clackium's pure-Clack SponsorBlock & uBlock YouTube rule engine.
// Run via: clack run tests/youtube_sponsorblock_test.cl (copies desktop/native/clackium_youtube.cl or runs in temp).

#[path = "../desktop/native/clackium_youtube.cl"]
mod clackium_youtube;

fn main() {
    // 1. Video ID validation (strict 11-char YouTube ID, blocks traversal/injection)
    assert!(clackium_youtube::is_valid_video_id("dQw4w9WgXcQ"));
    assert!(clackium_youtube::is_valid_video_id("aB0_-123456"));
    assert!(!clackium_youtube::is_valid_video_id(""));
    assert!(!clackium_youtube::is_valid_video_id("short"));
    assert!(!clackium_youtube::is_valid_video_id("tooLongVideoId123"));
    assert!(!clackium_youtube::is_valid_video_id("../etc/pass"));
    assert!(!clackium_youtube::is_valid_video_id("dQw4w9WgXc?"));
    println!("PASS [video-id-validation]");

    // 2. k-Anonymity SHA-256 4-hex prefix
    assert_eq!(clackium_youtube::sb_hash_prefix("dQw4w9WgXcQ"), "5f6b");
    assert_eq!(clackium_youtube::sb_hash_prefix("jNQXAC9IVRw").len(), 4);
    println!("PASS [k-anonymity-sha256-prefix]");

    // 3. Category defaults & mode validation
    let mut cats = clackium_youtube::SbCategories::defaults();
    assert_eq!(cats.mode_for("sponsor"), "skip");
    assert_eq!(cats.mode_for("selfpromo"), "skip");
    assert_eq!(cats.mode_for("interaction"), "skip");
    assert_eq!(cats.mode_for("intro"), "skip");
    assert_eq!(cats.mode_for("outro"), "skip");
    assert_eq!(cats.mode_for("preview"), "off");
    assert_eq!(cats.mode_for("music_offtopic"), "skip");
    assert_eq!(cats.mode_for("filler"), "off");
    assert_eq!(cats.mode_for("exclusive_access"), "show");
    assert_eq!(cats.mode_for("poi_highlight"), "show");
    assert!(cats.set_mode("sponsor", "mute"));
    assert_eq!(cats.mode_for("sponsor"), "mute");
    assert!(cats.set_mode("preview", "manual"));
    assert_eq!(cats.mode_for("preview"), "manual");
    assert!(!cats.set_mode("sponsor", "invalid_mode"));
    assert!(!cats.set_mode("poi_highlight", "skip"));
    assert!(cats.set_mode("poi_highlight", "off"));
    println!("PASS [category-modes]");

    // 4. Segment filtering, vote filtering, locked override, action mapping, and overlap merging
    let bucket = r#"[
        {"videoID":"otherVideo1","segments":[
            {"category":"sponsor","actionType":"skip","segment":[5.0,20.0],"UUID":"other1","votes":10,"locked":1}
        ]},
        {"videoID":"dQw4w9WgXcQ","segments":[
            {"category":"sponsor","actionType":"skip","segment":[10.0,25.0],"UUID":"s1","votes":5,"locked":0},
            {"category":"sponsor","actionType":"skip","segment":[20.0,38.0],"UUID":"s2","votes":3,"locked":0},
            {"category":"sponsor","actionType":"skip","segment":[50.0,50.1],"UUID":"too_short","votes":5,"locked":0},
            {"category":"sponsor","actionType":"skip","segment":[60.0,80.0],"UUID":"downvoted","votes":-4,"locked":0},
            {"category":"sponsor","actionType":"skip","segment":[90.0,105.0],"UUID":"locked_ok","votes":-3,"locked":1},
            {"category":"filler","actionType":"skip","segment":[110.0,120.0],"UUID":"filler_off","votes":5,"locked":0},
            {"category":"selfpromo","actionType":"mute","segment":[130.0,145.0],"UUID":"mute1","votes":2,"locked":0},
            {"category":"poi_highlight","actionType":"poi","segment":[160.0,160.0],"UUID":"poi1","votes":8,"locked":1},
            {"category":"exclusive_access","actionType":"full","segment":[0.0,0.0],"UUID":"full1","votes":4,"locked":0}
        ]}
    ]"#;
    let cfg = clackium_youtube::SbConfig::defaults();
    let segs = clackium_youtube::parse_and_filter_segments(bucket, "dQw4w9WgXcQ", &cfg);
    // Expected: full1 (0), merged s1+s2 (10..38), locked_ok (90..105), mute1 (130..145), poi1 (160)
    assert_eq!(segs.len(), 5);
    assert_eq!(segs[0].action, "full");
    assert_eq!(segs[0].category, "exclusive_access");
    assert_eq!(segs[1].action, "skip");
    assert!((segs[1].start - 10.0).abs() < 0.01);
    assert!((segs[1].end - 38.0).abs() < 0.01);
    assert_eq!(segs[2].action, "skip");
    assert!((segs[2].start - 90.0).abs() < 0.01);
    assert_eq!(segs[3].action, "mute");
    assert_eq!(segs[4].action, "poi");
    println!("PASS [segment-filter-and-overlap-merge]");

    // 4b. Overlapping segments of different categories must NOT overwrite sponsor green
    let cross_bucket = r#"[
        {"videoID":"dQw4w9WgXcQ","segments":[
            {"category":"intro","actionType":"skip","segment":[50.0,60.0],"UUID":"i1","votes":2,"locked":0},
            {"category":"sponsor","actionType":"skip","segment":[59.9,140.0],"UUID":"sp1","votes":3,"locked":0},
            {"category":"selfpromo","actionType":"skip","segment":[65.0,140.0],"UUID":"sf1","votes":1,"locked":0}
        ]}
    ]"#;
    let csegs = clackium_youtube::parse_and_filter_segments(cross_bucket, "dQw4w9WgXcQ", &cfg);
    assert_eq!(csegs.len(), 3);
    assert_eq!(csegs[0].category, "intro");
    assert_eq!(csegs[1].category, "sponsor");
    assert_eq!(csegs[1].color, "#00d400");
    assert_eq!(csegs[2].category, "selfpromo");
    println!("PASS [cross-category-overlap-preserves-sponsor-green]");

    // 5. uAssets declarative rule parser safety & accuracy
    let uassets = r#"
! uBlock Origin quick-fixes sample
youtube.com##+js(json-prune, playerResponse.adPlacements playerResponse.adExperimentalSlot playerResponse.videoDetails contents streamingData)
||www.youtube.com/youtubei/v1/get_watch?$xhr,1p,replace=/"adGetWatch2027"/"no_ads"/
www.youtube.com##+js(trusted-rpfr, '"adRpfr2027"', '"no_ads"', /get_watch?)
youtube.com#@##player-ads
youtube.com#@##masthead-bait
youtube.com##ytd-ad-future-slot-renderer
youtube.com##ytm-promoted-future-renderer
youtube.com##div:has-text(evil);alert(1)
youtube.com##body
"#;
    let mut rules = clackium_youtube::baseline_youtube_rules();
    let added = clackium_youtube::merge_uassets_text(&mut rules, uassets);
    assert!(added >= 5);
    assert!(rules.ad_keys.contains(&"adExperimentalSlot".to_string()));
    assert!(rules.ad_keys.contains(&"adGetWatch2027".to_string()));
    assert!(rules.ad_keys.contains(&"adRpfr2027".to_string()));
    assert!(rules.replace_keys.contains(&"adGetWatch2027".to_string()));
    assert!(rules.replace_keys.contains(&"adRpfr2027".to_string()));
    // Must NEVER prune structural playback keys
    assert!(!rules.ad_keys.contains(&"videoDetails".to_string()));
    assert!(!rules.ad_keys.contains(&"contents".to_string()));
    assert!(!rules.ad_keys.contains(&"streamingData".to_string()));
    // Must preserve bait exceptions
    assert!(rules.never_hide.contains(&"#player-ads".to_string()));
    assert!(rules.never_hide.contains(&"#masthead-bait".to_string()));
    // Must accept validated YouTube ad custom elements and reject arbitrary/unsafe selectors
    assert!(rules.ad_elements.contains(&"ytd-ad-future-slot-renderer".to_string()));
    assert!(rules.ad_elements.contains(&"ytm-promoted-future-renderer".to_string()));
    assert!(!rules.ad_elements.contains(&"div:has-text(evil);alert(1)".to_string()));
    assert!(!rules.ad_elements.contains(&"body".to_string()));
    println!("PASS [uassets-declarative-parser]");

    // 6. Invalid video ID lookup fails closed cleanly
    let bad = clackium_youtube::lookup_video_segments_json("../bad", false);
    assert!(bad.contains("\"ok\":false"));
    println!("PASS [invalid-lookup-rejected]");

    println!("ALL 7/7 CLACK YOUTUBE+SPONSORBLOCK TESTS PASSED");
}
