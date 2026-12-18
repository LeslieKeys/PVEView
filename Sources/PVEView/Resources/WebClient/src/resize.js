"use strict";
/*
   Copyright (C) 2014 by Jeremy P. White <jwhite@codeweavers.com>

   This file is part of spice-html5.

   spice-html5 is free software: you can redistribute it and/or modify
   it under the terms of the GNU Lesser General Public License as published by
   the Free Software Foundation, either version 3 of the License, or
   (at your option) any later version.

   spice-html5 is distributed in the hope that it will be useful,
   but WITHOUT ANY WARRANTY; without even the implied warranty of
   MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
   GNU Lesser General Public License for more details.

   You should have received a copy of the GNU Lesser General Public License
   along with spice-html5.  If not, see <http://www.gnu.org/licenses/>.
*/

function resize_helper(sc, force)
{
    if (!sc)
        return;

    sc.spice_resize_timer = undefined;

    if (sc.auto_resize === false)
        return;

    var container = document.getElementById('spice-area') || document.getElementById(sc.screen_id);
    if (!container)
        return;

    var scale = sc.hidpi_resize ? (window.devicePixelRatio || 1) : 1;
    var w = Math.floor(container.clientWidth * scale);
    var h = Math.floor(container.clientHeight * scale);

    if (w < 320 || h < 240)
        return;

    /* SPICE monitor dimensions are aligned to eight pixels. */
    w -= (w % 8);
    h -= (h % 8);

    if (!sc.agent_connected)
        return;

    var canvas = document.querySelector('#' + sc.screen_id + ' canvas');
    if (!force && sc.last_requested_size &&
        sc.last_requested_size.w === w && sc.last_requested_size.h === h &&
        canvas && canvas.width === w && canvas.height === h)
    {
        return;
    }

    sc.last_requested_size = { w: w, h: h };
    sc.resize_window(0, w, h, 32, 0, 0);
}

function handle_resize(e)
{
    var sc = window.spice_connection;

    /* The listener can outlive the connection it was registered for. */
    if (!sc || sc.auto_resize === false)
        return;

    if (sc.spice_resize_timer)
    {
        window.clearTimeout(sc.spice_resize_timer);
        sc.spice_resize_timer = undefined;
    }

    sc.spice_resize_timer = window.setTimeout(resize_helper, 180, sc, false);
}

export {
  resize_helper,
  handle_resize,
};
