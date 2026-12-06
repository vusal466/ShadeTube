# Developer test programs. Each module owns a sub-folder with its own CMakeLists.txt.
if(WIN32)
    set(_linux_only_tests localscan)   # Linux APIs throughout (mount points, exact-case paths): not built here
    file(GLOB _test_dirs LIST_DIRECTORIES true ${CMAKE_CURRENT_SOURCE_DIR}/*)
    foreach(_dir ${_test_dirs})
        get_filename_component(_name ${_dir} NAME)
        if(IS_DIRECTORY ${_dir} AND EXISTS ${_dir}/CMakeLists.txt AND NOT _name IN_LIST _linux_only_tests)
            add_subdirectory(${_dir})
        endif()
    endforeach()
    return()
endif()

# iPadOS (docs/ipad/PLAN.md P3): the offline programs whose code is in the modules ported so far (the ST_IOS_* switches
# in the top-level CMakeLists.txt: core, catalog, musicbrainz, spotify, youtube, ytmusic, lyrics), run inside the
# simulator by tools/ios/run-tests.sh. Grow the list with the modules (P4-P7).
# Left out for now (they link or compile what is not on iOS yet, or need what iOS lacks):
#   autoeq, automix, cast, downloads, localscan, lyrics, preview, queueundo, recognize, smartshuffle, tags,
#   video, visualizer     not tried yet (st_audio / st_player / st_video / st_recognize; P7 added the audio ones above)
#   browse, library, uiport                      st_ui (P5)
#   collections, daylist, tags                   test helper targets (st_edit, st_test, st_embed, st_linux) or st_ui
#   coreport, streamquality, worldmap            st_embed (assets embedded into the program: st_embed_assets ALL needs
#                                                the Mach-O .incbin form on iOS too: check with the first run)
#   desktop, login, smtc                         GTK / WebKit / MPRIS (st_linux)
#   remote                                       app/RemoteServer.cpp includes <net/if_arp.h>, which the iOS SDK lacks
#   audio                                        online only (YouTube asks the CI runner to sign in: "not a bot")
#   liveaudio                                    its mock Icecast server is a Python script (no Python in the simulator)
#   ytmhistory/ytmsync are in: they need only core + GLib (SHA-1)
set(_ios_tests
    accounts
    altsource
    audiobooks
    audiocache
    audiodsp
    codecs
    contentfilter
    credits
    crossfeed
    history
    homecontrols
    jam
    jsengine
    key
    links
    matching
    musicbrainz
    network
    newreleases
    playback
    podcasts
    proxy
    queues
    radio
    review
    rules
    scrobble
    services
    smartlists
    sponsorblock
    stats
    tempo
    userdata
    ytmhistory
    ytmsync
    ytmusic
)
if(ST_IOS)
    foreach(_dir ${_ios_tests})
        add_subdirectory(${CMAKE_CURRENT_SOURCE_DIR}/${_dir})
    endforeach()
    if(EXISTS ${CMAKE_CURRENT_SOURCE_DIR}/ios)
        add_subdirectory(${CMAKE_CURRENT_SOURCE_DIR}/ios)   # the UIKit run loop test app
    endif()
    return()
endif()

# Linux: only the folders whose programs build there (their modules are ON in the top-level CMakeLists.txt and their
# sources are ported). Add yours when it builds and passes on Linux, one line each, in alphabetical order.
# tests/TestEnv.h (console, temp folder, environment, the UI queue) and tests/TestSocket.h (Winsock names over BSD
# sockets) help a test program build on both.
set(_linux_tests
    accounts
    altsource
    audio
    audiobooks
    audiocache
    audiodsp
    autoeq
    automix
    browse
    cast
    codecs
    collections
    contentfilter
    coreport
    credits
    crossfeed
    daylist
    desktop
    downloads
    history
    homecontrols
    jam
    jsengine
    key
    library
    links
    liveaudio
    localscan
    login
    lyrics
    matching
    musicbrainz
    network
    newreleases
    playback
    podcasts
    preview
    proxy
    queues
    queueundo
    radio
    recognize
    remote
    review
    rules
    scrobble
    services
    smartlists
    smartshuffle
    smtc
    sponsorblock
    stats
    streamquality
    tags
    tempo
    uiport
    userdata
    video
    visualizer
    worldmap
    ytmhistory
    ytmsync
    ytmusic
)
foreach(_dir ${_linux_tests})
    add_subdirectory(${CMAKE_CURRENT_SOURCE_DIR}/${_dir})
endforeach()
