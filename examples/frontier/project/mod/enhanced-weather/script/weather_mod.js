// SPDX-License-Identifier: MIT

let lastInterval = -1;
let alarm = 0;

function on_update(domain, entity) {
    const interval = Math.floor(Number(bluelava.domain_simulation_time(domain)) / 6000000000);
    if (interval !== lastInterval && interval % 3 === 1) {
        if (!alarm) alarm = bluelava.audio_source(domain, entity);
        bluelava.audio_play(alarm);
    }
    lastInterval = interval;
}
