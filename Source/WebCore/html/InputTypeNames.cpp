/*
 * Copyright (C) 2012 Apple Inc. All rights reserved.
 * Copyright (C) 2010, 2012 Google Inc. All rights reserved.
 *
 * This library is free software; you can redistribute it and/or
 * modify it under the terms of the GNU Library General Public
 * License as published by the Free Software Foundation; either
 * version 2 of the License, or (at your option) any later version.
 *
 * This library is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
 * Library General Public License for more details.
 *
 * You should have received a copy of the GNU Library General Public License
 * along with this library; see the file COPYING.LIB.  If not, write to
 * the Free Software Foundation, Inc., 51 Franklin Street, Fifth Floor,
 * Boston, MA 02110-1301, USA.
 *
 */

#include "config.h"
#include "InputTypeNames.h"

#include "CommonAtomStrings.h"
#include "HTMLNames.h"
#include <wtf/text/AtomStrings.h>

namespace WebCore::InputTypeNames {

// The type names must be lowercased because they will be the return values of
// input.type and input.type must be lowercase according to DOM Level 2.

const AtomString& button()
{
    return HTMLNames::buttonTag->localName();
}

const AtomString& checkbox()
{
    return WTF::AtomStrings::checkboxAtom();
}

const AtomString& color()
{
    return WTF::AtomStrings::colorAtom();
}

const AtomString& date()
{
    return WTF::AtomStrings::dateAtom();
}

const AtomString& datetimelocal()
{
    return WTF::AtomStrings::datetimeLocalAtom();
}

const AtomString& email()
{
    return emailAtom();
}

const AtomString& file()
{
    return WTF::AtomStrings::fileAtom();
}

const AtomString& hidden()
{
    return WTF::AtomStrings::hiddenAtom();
}

const AtomString& image()
{
    return WTF::AtomStrings::imageAtom();
}

const AtomString& month()
{
    return WTF::AtomStrings::monthAtom();
}

const AtomString& number()
{
    return WTF::AtomStrings::numberAtom();
}

const AtomString& password()
{
    return WTF::AtomStrings::passwordAtom();
}

const AtomString& radio()
{
    return WTF::AtomStrings::radioAtom();
}

const AtomString& range()
{
    return WTF::AtomStrings::rangeAtom();
}

const AtomString& reset()
{
    return resetAtom();
}

const AtomString& search()
{
    return searchAtom();
}

const AtomString& submit()
{
    return submitAtom();
}

const AtomString& telephone()
{
    return telAtom();
}

const AtomString& text()
{
    return textAtom();
}

const AtomString& time()
{
    return WTF::AtomStrings::timeAtom();
}

const AtomString& url()
{
    return urlAtom();
}

const AtomString& week()
{
    return WTF::AtomStrings::weekAtom();
}

} // namespace WebCore::InputTypeNames
