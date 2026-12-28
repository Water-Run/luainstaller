--[[
Static distribution materials installed with the Lua module.

Author:
    WaterRun
File:
    distribution_files.lua
Date:
    2026-07-18
Updated:
    2026-12-15
]]

return {
    {
        source = "LICENSES/LuaJIT-MIT.txt",
        destination = ".luai/licenses/LuaJIT-MIT.txt",
        content = [====[===============================================================================
LuaJIT -- a Just-In-Time Compiler for Lua. https://luajit.org/

Copyright (C) 2005-2026 Mike Pall. All rights reserved.

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in
all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.  IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
THE SOFTWARE.

[ MIT license: https://www.opensource.org/licenses/mit-license.php ]

===============================================================================
[ LuaJIT includes code from Lua 5.1/5.2, which has this license statement: ]

Copyright (C) 1994-2012 Lua.org, PUC-Rio.

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in
all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.  IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
THE SOFTWARE.

===============================================================================
[ LuaJIT includes code from dlmalloc, which has this license statement: ]

This is a version (aka dlmalloc) of malloc/free/realloc written by
Doug Lea and released to the public domain, as explained at
https://creativecommons.org/licenses/publicdomain

===============================================================================
]====],
    },
    {
        source = "LICENSES/Lua-MIT.txt",
        destination = ".luai/licenses/Lua-MIT.txt",
        content = [====[Copyright © 1994–2026 Lua.org, PUC-Rio.

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in
all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.  IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
THE SOFTWARE.
]====],
    },
    {
        source = "LICENSE",
        destination = ".luai/licenses/LGPL-3.0-or-later.txt",
        content = [====[                   GNU LESSER GENERAL PUBLIC LICENSE
                       Version 3, 29 June 2007

 Copyright (C) 2007 Free Software Foundation, Inc. <https://fsf.org/>
 Everyone is permitted to copy and distribute verbatim copies
 of this license document, but changing it is not allowed.


  This version of the GNU Lesser General Public License incorporates
the terms and conditions of version 3 of the GNU General Public
License, supplemented by the additional permissions listed below.

  0. Additional Definitions.

  As used herein, "this License" refers to version 3 of the GNU Lesser
General Public License, and the "GNU GPL" refers to version 3 of the GNU
General Public License.

  "The Library" refers to a covered work governed by this License,
other than an Application or a Combined Work as defined below.

  An "Application" is any work that makes use of an interface provided
by the Library, but which is not otherwise based on the Library.
Defining a subclass of a class defined by the Library is deemed a mode
of using an interface provided by the Library.

  A "Combined Work" is a work produced by combining or linking an
Application with the Library.  The particular version of the Library
with which the Combined Work was made is also called the "Linked
Version".

  The "Minimal Corresponding Source" for a Combined Work means the
Corresponding Source for the Combined Work, excluding any source code
for portions of the Combined Work that, considered in isolation, are
based on the Application, and not on the Linked Version.

  The "Corresponding Application Code" for a Combined Work means the
object code and/or source code for the Application, including any data
and utility programs needed for reproducing the Combined Work from the
Application, but excluding the System Libraries of the Combined Work.

  1. Exception to Section 3 of the GNU GPL.

  You may convey a covered work under sections 3 and 4 of this License
without being bound by section 3 of the GNU GPL.

  2. Conveying Modified Versions.

  If you modify a copy of the Library, and, in your modifications, a
facility refers to a function or data to be supplied by an Application
that uses the facility (other than as an argument passed when the
facility is invoked), then you may convey a copy of the modified
version:

   a) under this License, provided that you make a good faith effort to
   ensure that, in the event an Application does not supply the
   function or data, the facility still operates, and performs
   whatever part of its purpose remains meaningful, or

   b) under the GNU GPL, with none of the additional permissions of
   this License applicable to that copy.

  3. Object Code Incorporating Material from Library Header Files.

  The object code form of an Application may incorporate material from
a header file that is part of the Library.  You may convey such object
code under terms of your choice, provided that, if the incorporated
material is not limited to numerical parameters, data structure
layouts and accessors, or small macros, inline functions and templates
(ten or fewer lines in length), you do both of the following:

   a) Give prominent notice with each copy of the object code that the
   Library is used in it and that the Library and its use are
   covered by this License.

   b) Accompany the object code with a copy of the GNU GPL and this license
   document.

  4. Combined Works.

  You may convey a Combined Work under terms of your choice that,
taken together, effectively do not restrict modification of the
portions of the Library contained in the Combined Work and reverse
engineering for debugging such modifications, if you also do each of
the following:

   a) Give prominent notice with each copy of the Combined Work that
   the Library is used in it and that the Library and its use are
   covered by this License.

   b) Accompany the Combined Work with a copy of the GNU GPL and this license
   document.

   c) For a Combined Work that displays copyright notices during
   execution, include the copyright notice for the Library among
   these notices, as well as a reference directing the user to the
   copies of the GNU GPL and this license document.

   d) Do one of the following:

       0) Convey the Minimal Corresponding Source under the terms of this
       License, and the Corresponding Application Code in a form
       suitable for, and under terms that permit, the user to
       recombine or relink the Application with a modified version of
       the Linked Version to produce a modified Combined Work, in the
       manner specified by section 6 of the GNU GPL for conveying
       Corresponding Source.

       1) Use a suitable shared library mechanism for linking with the
       Library.  A suitable mechanism is one that (a) uses at run time
       a copy of the Library already present on the user's computer
       system, and (b) will operate properly with a modified version
       of the Library that is interface-compatible with the Linked
       Version.

   e) Provide Installation Information, but only if you would otherwise
   be required to provide such information under section 6 of the
   GNU GPL, and only to the extent that such information is
   necessary to install and execute a modified version of the
   Combined Work produced by recombining or relinking the
   Application with a modified version of the Linked Version. (If
   you use option 4d0, the Installation Information must accompany
   the Minimal Corresponding Source and Corresponding Application
   Code. If you use option 4d1, you must provide the Installation
   Information in the manner specified by section 6 of the GNU GPL
   for conveying Corresponding Source.)

  5. Combined Libraries.

  You may place library facilities that are a work based on the
Library side by side in a single library together with other library
facilities that are not Applications and are not covered by this
License, and convey such a combined library under terms of your
choice, if you do both of the following:

   a) Accompany the combined library with a copy of the same work based
   on the Library, uncombined with any other library facilities,
   conveyed under the terms of this License.

   b) Give prominent notice with the combined library that part of it
   is a work based on the Library, and explaining where to find the
   accompanying uncombined form of the same work.

  6. Revised Versions of the GNU Lesser General Public License.

  The Free Software Foundation may publish revised and/or new versions
of the GNU Lesser General Public License from time to time. Such new
versions will be similar in spirit to the present version, but may
differ in detail to address new problems or concerns.

  Each version is given a distinguishing version number. If the
Library as you received it specifies that a certain numbered version
of the GNU Lesser General Public License "or any later version"
applies to it, you have the option of following the terms and
conditions either of that published version or of any later version
published by the Free Software Foundation. If the Library as you
received it does not specify a version number of the GNU Lesser
General Public License, you may choose any version of the GNU Lesser
General Public License ever published by the Free Software Foundation.

  If the Library as you received it specifies that a proxy can decide
whether future versions of the GNU Lesser General Public License shall
apply, that proxy's public statement of acceptance of any version is
permanent authorization for you to choose that version for the
Library.
]====],
    },
    {
        source = "LICENSES/GPL-3.0-or-later.txt",
        destination = ".luai/licenses/GPL-3.0-or-later.txt",
        content = [====[                    GNU GENERAL PUBLIC LICENSE
                       Version 3, 29 June 2007

 Copyright (C) 2007 Free Software Foundation, Inc. <https://fsf.org/>
 Everyone is permitted to copy and distribute verbatim copies
 of this license document, but changing it is not allowed.

                            Preamble

  The GNU General Public License is a free, copyleft license for
software and other kinds of works.

  The licenses for most software and other practical works are designed
to take away your freedom to share and change the works.  By contrast,
the GNU General Public License is intended to guarantee your freedom to
share and change all versions of a program--to make sure it remains free
software for all its users.  We, the Free Software Foundation, use the
GNU General Public License for most of our software; it applies also to
any other work released this way by its authors.  You can apply it to
your programs, too.

  When we speak of free software, we are referring to freedom, not
price.  Our General Public Licenses are designed to make sure that you
have the freedom to distribute copies of free software (and charge for
them if you wish), that you receive source code or can get it if you
want it, that you can change the software or use pieces of it in new
free programs, and that you know you can do these things.

  To protect your rights, we need to prevent others from denying you
these rights or asking you to surrender the rights.  Therefore, you have
certain responsibilities if you distribute copies of the software, or if
you modify it: responsibilities to respect the freedom of others.

  For example, if you distribute copies of such a program, whether
gratis or for a fee, you must pass on to the recipients the same
freedoms that you received.  You must make sure that they, too, receive
or can get the source code.  And you must show them these terms so they
know their rights.

  Developers that use the GNU GPL protect your rights with two steps:
(1) assert copyright on the software, and (2) offer you this License
giving you legal permission to copy, distribute and/or modify it.

  For the developers' and authors' protection, the GPL clearly explains
that there is no warranty for this free software.  For both users' and
authors' sake, the GPL requires that modified versions be marked as
changed, so that their problems will not be attributed erroneously to
authors of previous versions.

  Some devices are designed to deny users access to install or run
modified versions of the software inside them, although the manufacturer
can do so.  This is fundamentally incompatible with the aim of
protecting users' freedom to change the software.  The systematic
pattern of such abuse occurs in the area of products for individuals to
use, which is precisely where it is most unacceptable.  Therefore, we
have designed this version of the GPL to prohibit the practice for those
products.  If such problems arise substantially in other domains, we
stand ready to extend this provision to those domains in future versions
of the GPL, as needed to protect the freedom of users.

  Finally, every program is threatened constantly by software patents.
States should not allow patents to restrict development and use of
software on general-purpose computers, but in those that do, we wish to
avoid the special danger that patents applied to a free program could
make it effectively proprietary.  To prevent this, the GPL assures that
patents cannot be used to render the program non-free.

  The precise terms and conditions for copying, distribution and
modification follow.

                       TERMS AND CONDITIONS

  0. Definitions.

  "This License" refers to version 3 of the GNU General Public License.

  "Copyright" also means copyright-like laws that apply to other kinds of
works, such as semiconductor masks.

  "The Program" refers to any copyrightable work licensed under this
License.  Each licensee is addressed as "you".  "Licensees" and
"recipients" may be individuals or organizations.

  To "modify" a work means to copy from or adapt all or part of the work
in a fashion requiring copyright permission, other than the making of an
exact copy.  The resulting work is called a "modified version" of the
earlier work or a work "based on" the earlier work.

  A "covered work" means either the unmodified Program or a work based
on the Program.

  To "propagate" a work means to do anything with it that, without
permission, would make you directly or secondarily liable for
infringement under applicable copyright law, except executing it on a
computer or modifying a private copy.  Propagation includes copying,
distribution (with or without modification), making available to the
public, and in some countries other activities as well.

  To "convey" a work means any kind of propagation that enables other
parties to make or receive copies.  Mere interaction with a user through
a computer network, with no transfer of a copy, is not conveying.

  An interactive user interface displays "Appropriate Legal Notices"
to the extent that it includes a convenient and prominently visible
feature that (1) displays an appropriate copyright notice, and (2)
tells the user that there is no warranty for the work (except to the
extent that warranties are provided), that licensees may convey the
work under this License, and how to view a copy of this License.  If
the interface presents a list of user commands or options, such as a
menu, a prominent item in the list meets this criterion.

  1. Source Code.

  The "source code" for a work means the preferred form of the work
for making modifications to it.  "Object code" means any non-source
form of a work.

  A "Standard Interface" means an interface that either is an official
standard defined by a recognized standards body, or, in the case of
interfaces specified for a particular programming language, one that
is widely used among developers working in that language.

  The "System Libraries" of an executable work include anything, other
than the work as a whole, that (a) is included in the normal form of
packaging a Major Component, but which is not part of that Major
Component, and (b) serves only to enable use of the work with that
Major Component, or to implement a Standard Interface for which an
implementation is available to the public in source code form.  A
"Major Component", in this context, means a major essential component
(kernel, window system, and so on) of the specific operating system
(if any) on which the executable work runs, or a compiler used to
produce the work, or an object code interpreter used to run it.

  The "Corresponding Source" for a work in object code form means all
the source code needed to generate, install, and (for an executable
work) run the object code and to modify the work, including scripts to
control those activities.  However, it does not include the work's
System Libraries, or general-purpose tools or generally available free
programs which are used unmodified in performing those activities but
which are not part of the work.  For example, Corresponding Source
includes interface definition files associated with source files for
the work, and the source code for shared libraries and dynamically
linked subprograms that the work is specifically designed to require,
such as by intimate data communication or control flow between those
subprograms and other parts of the work.

  The Corresponding Source need not include anything that users
can regenerate automatically from other parts of the Corresponding
Source.

  The Corresponding Source for a work in source code form is that
same work.

  2. Basic Permissions.

  All rights granted under this License are granted for the term of
copyright on the Program, and are irrevocable provided the stated
conditions are met.  This License explicitly affirms your unlimited
permission to run the unmodified Program.  The output from running a
covered work is covered by this License only if the output, given its
content, constitutes a covered work.  This License acknowledges your
rights of fair use or other equivalent, as provided by copyright law.

  You may make, run and propagate covered works that you do not
convey, without conditions so long as your license otherwise remains
in force.  You may convey covered works to others for the sole purpose
of having them make modifications exclusively for you, or provide you
with facilities for running those works, provided that you comply with
the terms of this License in conveying all material for which you do
not control copyright.  Those thus making or running the covered works
for you must do so exclusively on your behalf, under your direction
and control, on terms that prohibit them from making any copies of
your copyrighted material outside their relationship with you.

  Conveying under any other circumstances is permitted solely under
the conditions stated below.  Sublicensing is not allowed; section 10
makes it unnecessary.

  3. Protecting Users' Legal Rights From Anti-Circumvention Law.

  No covered work shall be deemed part of an effective technological
measure under any applicable law fulfilling obligations under article
11 of the WIPO copyright treaty adopted on 20 December 1996, or
similar laws prohibiting or restricting circumvention of such
measures.

  When you convey a covered work, you waive any legal power to forbid
circumvention of technological measures to the extent such circumvention
is effected by exercising rights under this License with respect to
the covered work, and you disclaim any intention to limit operation or
modification of the work as a means of enforcing, against the work's
users, your or third parties' legal rights to forbid circumvention of
technological measures.

  4. Conveying Verbatim Copies.

  You may convey verbatim copies of the Program's source code as you
receive it, in any medium, provided that you conspicuously and
appropriately publish on each copy an appropriate copyright notice;
keep intact all notices stating that this License and any
non-permissive terms added in accord with section 7 apply to the code;
keep intact all notices of the absence of any warranty; and give all
recipients a copy of this License along with the Program.

  You may charge any price or no price for each copy that you convey,
and you may offer support or warranty protection for a fee.

  5. Conveying Modified Source Versions.

  You may convey a work based on the Program, or the modifications to
produce it from the Program, in the form of source code under the
terms of section 4, provided that you also meet all of these conditions:

    a) The work must carry prominent notices stating that you modified
    it, and giving a relevant date.

    b) The work must carry prominent notices stating that it is
    released under this License and any conditions added under section
    7.  This requirement modifies the requirement in section 4 to
    "keep intact all notices".

    c) You must license the entire work, as a whole, under this
    License to anyone who comes into possession of a copy.  This
    License will therefore apply, along with any applicable section 7
    additional terms, to the whole of the work, and all its parts,
    regardless of how they are packaged.  This License gives no
    permission to license the work in any other way, but it does not
    invalidate such permission if you have separately received it.

    d) If the work has interactive user interfaces, each must display
    Appropriate Legal Notices; however, if the Program has interactive
    interfaces that do not display Appropriate Legal Notices, your
    work need not make them do so.

  A compilation of a covered work with other separate and independent
works, which are not by their nature extensions of the covered work,
and which are not combined with it such as to form a larger program,
in or on a volume of a storage or distribution medium, is called an
"aggregate" if the compilation and its resulting copyright are not
used to limit the access or legal rights of the compilation's users
beyond what the individual works permit.  Inclusion of a covered work
in an aggregate does not cause this License to apply to the other
parts of the aggregate.

  6. Conveying Non-Source Forms.

  You may convey a covered work in object code form under the terms
of sections 4 and 5, provided that you also convey the
machine-readable Corresponding Source under the terms of this License,
in one of these ways:

    a) Convey the object code in, or embodied in, a physical product
    (including a physical distribution medium), accompanied by the
    Corresponding Source fixed on a durable physical medium
    customarily used for software interchange.

    b) Convey the object code in, or embodied in, a physical product
    (including a physical distribution medium), accompanied by a
    written offer, valid for at least three years and valid for as
    long as you offer spare parts or customer support for that product
    model, to give anyone who possesses the object code either (1) a
    copy of the Corresponding Source for all the software in the
    product that is covered by this License, on a durable physical
    medium customarily used for software interchange, for a price no
    more than your reasonable cost of physically performing this
    conveying of source, or (2) access to copy the
    Corresponding Source from a network server at no charge.

    c) Convey individual copies of the object code with a copy of the
    written offer to provide the Corresponding Source.  This
    alternative is allowed only occasionally and noncommercially, and
    only if you received the object code with such an offer, in accord
    with subsection 6b.

    d) Convey the object code by offering access from a designated
    place (gratis or for a charge), and offer equivalent access to the
    Corresponding Source in the same way through the same place at no
    further charge.  You need not require recipients to copy the
    Corresponding Source along with the object code.  If the place to
    copy the object code is a network server, the Corresponding Source
    may be on a different server (operated by you or a third party)
    that supports equivalent copying facilities, provided you maintain
    clear directions next to the object code saying where to find the
    Corresponding Source.  Regardless of what server hosts the
    Corresponding Source, you remain obligated to ensure that it is
    available for as long as needed to satisfy these requirements.

    e) Convey the object code using peer-to-peer transmission, provided
    you inform other peers where the object code and Corresponding
    Source of the work are being offered to the general public at no
    charge under subsection 6d.

  A separable portion of the object code, whose source code is excluded
from the Corresponding Source as a System Library, need not be
included in conveying the object code work.

  A "User Product" is either (1) a "consumer product", which means any
tangible personal property which is normally used for personal, family,
or household purposes, or (2) anything designed or sold for incorporation
into a dwelling.  In determining whether a product is a consumer product,
doubtful cases shall be resolved in favor of coverage.  For a particular
product received by a particular user, "normally used" refers to a
typical or common use of that class of product, regardless of the status
of the particular user or of the way in which the particular user
actually uses, or expects or is expected to use, the product.  A product
is a consumer product regardless of whether the product has substantial
commercial, industrial or non-consumer uses, unless such uses represent
the only significant mode of use of the product.

  "Installation Information" for a User Product means any methods,
procedures, authorization keys, or other information required to install
and execute modified versions of a covered work in that User Product from
a modified version of its Corresponding Source.  The information must
suffice to ensure that the continued functioning of the modified object
code is in no case prevented or interfered with solely because
modification has been made.

  If you convey an object code work under this section in, or with, or
specifically for use in, a User Product, and the conveying occurs as
part of a transaction in which the right of possession and use of the
User Product is transferred to the recipient in perpetuity or for a
fixed term (regardless of how the transaction is characterized), the
Corresponding Source conveyed under this section must be accompanied
by the Installation Information.  But this requirement does not apply
if neither you nor any third party retains the ability to install
modified object code on the User Product (for example, the work has
been installed in ROM).

  The requirement to provide Installation Information does not include a
requirement to continue to provide support service, warranty, or updates
for a work that has been modified or installed by the recipient, or for
the User Product in which it has been modified or installed.  Access to a
network may be denied when the modification itself materially and
adversely affects the operation of the network or violates the rules and
protocols for communication across the network.

  Corresponding Source conveyed, and Installation Information provided,
in accord with this section must be in a format that is publicly
documented (and with an implementation available to the public in
source code form), and must require no special password or key for
unpacking, reading or copying.

  7. Additional Terms.

  "Additional permissions" are terms that supplement the terms of this
License by making exceptions from one or more of its conditions.
Additional permissions that are applicable to the entire Program shall
be treated as though they were included in this License, to the extent
that they are valid under applicable law.  If additional permissions
apply only to part of the Program, that part may be used separately
under those permissions, but the entire Program remains governed by
this License without regard to the additional permissions.

  When you convey a copy of a covered work, you may at your option
remove any additional permissions from that copy, or from any part of
it.  (Additional permissions may be written to require their own
removal in certain cases when you modify the work.)  You may place
additional permissions on material, added by you to a covered work,
for which you have or can give appropriate copyright permission.

  Notwithstanding any other provision of this License, for material you
add to a covered work, you may (if authorized by the copyright holders of
that material) supplement the terms of this License with terms:

    a) Disclaiming warranty or limiting liability differently from the
    terms of sections 15 and 16 of this License; or

    b) Requiring preservation of specified reasonable legal notices or
    author attributions in that material or in the Appropriate Legal
    Notices displayed by works containing it; or

    c) Prohibiting misrepresentation of the origin of that material, or
    requiring that modified versions of such material be marked in
    reasonable ways as different from the original version; or

    d) Limiting the use for publicity purposes of names of licensors or
    authors of the material; or

    e) Declining to grant rights under trademark law for use of some
    trade names, trademarks, or service marks; or

    f) Requiring indemnification of licensors and authors of that
    material by anyone who conveys the material (or modified versions of
    it) with contractual assumptions of liability to the recipient, for
    any liability that these contractual assumptions directly impose on
    those licensors and authors.

  All other non-permissive additional terms are considered "further
restrictions" within the meaning of section 10.  If the Program as you
received it, or any part of it, contains a notice stating that it is
governed by this License along with a term that is a further
restriction, you may remove that term.  If a license document contains
a further restriction but permits relicensing or conveying under this
License, you may add to a covered work material governed by the terms
of that license document, provided that the further restriction does
not survive such relicensing or conveying.

  If you add terms to a covered work in accord with this section, you
must place, in the relevant source files, a statement of the
additional terms that apply to those files, or a notice indicating
where to find the applicable terms.

  Additional terms, permissive or non-permissive, may be stated in the
form of a separately written license, or stated as exceptions;
the above requirements apply either way.

  8. Termination.

  You may not propagate or modify a covered work except as expressly
provided under this License.  Any attempt otherwise to propagate or
modify it is void, and will automatically terminate your rights under
this License (including any patent licenses granted under the third
paragraph of section 11).

  However, if you cease all violation of this License, then your
license from a particular copyright holder is reinstated (a)
provisionally, unless and until the copyright holder explicitly and
finally terminates your license, and (b) permanently, if the copyright
holder fails to notify you of the violation by some reasonable means
prior to 60 days after the cessation.

  Moreover, your license from a particular copyright holder is
reinstated permanently if the copyright holder notifies you of the
violation by some reasonable means, this is the first time you have
received notice of violation of this License (for any work) from that
copyright holder, and you cure the violation prior to 30 days after
your receipt of the notice.

  Termination of your rights under this section does not terminate the
licenses of parties who have received copies or rights from you under
this License.  If your rights have been terminated and not permanently
reinstated, you do not qualify to receive new licenses for the same
material under section 10.

  9. Acceptance Not Required for Having Copies.

  You are not required to accept this License in order to receive or
run a copy of the Program.  Ancillary propagation of a covered work
occurring solely as a consequence of using peer-to-peer transmission
to receive a copy likewise does not require acceptance.  However,
nothing other than this License grants you permission to propagate or
modify any covered work.  These actions infringe copyright if you do
not accept this License.  Therefore, by modifying or propagating a
covered work, you indicate your acceptance of this License to do so.

  10. Automatic Licensing of Downstream Recipients.

  Each time you convey a covered work, the recipient automatically
receives a license from the original licensors, to run, modify and
propagate that work, subject to this License.  You are not responsible
for enforcing compliance by third parties with this License.

  An "entity transaction" is a transaction transferring control of an
organization, or substantially all assets of one, or subdividing an
organization, or merging organizations.  If propagation of a covered
work results from an entity transaction, each party to that
transaction who receives a copy of the work also receives whatever
licenses to the work the party's predecessor in interest had or could
give under the previous paragraph, plus a right to possession of the
Corresponding Source of the work from the predecessor in interest, if
the predecessor has it or can get it with reasonable efforts.

  You may not impose any further restrictions on the exercise of the
rights granted or affirmed under this License.  For example, you may
not impose a license fee, royalty, or other charge for exercise of
rights granted under this License, and you may not initiate litigation
(including a cross-claim or counterclaim in a lawsuit) alleging that
any patent claim is infringed by making, using, selling, offering for
sale, or importing the Program or any portion of it.

  11. Patents.

  A "contributor" is a copyright holder who authorizes use under this
License of the Program or a work on which the Program is based.  The
work thus licensed is called the contributor's "contributor version".

  A contributor's "essential patent claims" are all patent claims
owned or controlled by the contributor, whether already acquired or
hereafter acquired, that would be infringed by some manner, permitted
by this License, of making, using, or selling its contributor version,
but do not include claims that would be infringed only as a
consequence of further modification of the contributor version.  For
purposes of this definition, "control" includes the right to grant
patent sublicenses in a manner consistent with the requirements of
this License.

  Each contributor grants you a non-exclusive, worldwide, royalty-free
patent license under the contributor's essential patent claims, to
make, use, sell, offer for sale, import and otherwise run, modify and
propagate the contents of its contributor version.

  In the following three paragraphs, a "patent license" is any express
agreement or commitment, however denominated, not to enforce a patent
(such as an express permission to practice a patent or covenant not to
sue for patent infringement).  To "grant" such a patent license to a
party means to make such an agreement or commitment not to enforce a
patent against the party.

  If you convey a covered work, knowingly relying on a patent license,
and the Corresponding Source of the work is not available for anyone
to copy, free of charge and under the terms of this License, through a
publicly available network server or other readily accessible means,
then you must either (1) cause the Corresponding Source to be so
available, or (2) arrange to deprive yourself of the benefit of the
patent license for this particular work, or (3) arrange, in a manner
consistent with the requirements of this License, to extend the patent
license to downstream recipients.  "Knowingly relying" means you have
actual knowledge that, but for the patent license, your conveying the
covered work in a country, or your recipient's use of the covered work
in a country, would infringe one or more identifiable patents in that
country that you have reason to believe are valid.

  If, pursuant to or in connection with a single transaction or
arrangement, you convey, or propagate by procuring conveyance of, a
covered work, and grant a patent license to some of the parties
receiving the covered work authorizing them to use, propagate, modify
or convey a specific copy of the covered work, then the patent license
you grant is automatically extended to all recipients of the covered
work and works based on it.

  A patent license is "discriminatory" if it does not include within
the scope of its coverage, prohibits the exercise of, or is
conditioned on the non-exercise of one or more of the rights that are
specifically granted under this License.  You may not convey a covered
work if you are a party to an arrangement with a third party that is
in the business of distributing software, under which you make payment
to the third party based on the extent of your activity of conveying
the work, and under which the third party grants, to any of the
parties who would receive the covered work from you, a discriminatory
patent license (a) in connection with copies of the covered work
conveyed by you (or copies made from those copies), or (b) primarily
for and in connection with specific products or compilations that
contain the covered work, unless you entered into that arrangement,
or that patent license was granted, prior to 28 March 2007.

  Nothing in this License shall be construed as excluding or limiting
any implied license or other defenses to infringement that may
otherwise be available to you under applicable patent law.

  12. No Surrender of Others' Freedom.

  If conditions are imposed on you (whether by court order, agreement or
otherwise) that contradict the conditions of this License, they do not
excuse you from the conditions of this License.  If you cannot convey a
covered work so as to satisfy simultaneously your obligations under this
License and any other pertinent obligations, then as a consequence you may
not convey it at all.  For example, if you agree to terms that obligate you
to collect a royalty for further conveying from those to whom you convey
the Program, the only way you could satisfy both those terms and this
License would be to refrain entirely from conveying the Program.

  13. Use with the GNU Affero General Public License.

  Notwithstanding any other provision of this License, you have
permission to link or combine any covered work with a work licensed
under version 3 of the GNU Affero General Public License into a single
combined work, and to convey the resulting work.  The terms of this
License will continue to apply to the part which is the covered work,
but the special requirements of the GNU Affero General Public License,
section 13, concerning interaction through a network will apply to the
combination as such.

  14. Revised Versions of this License.

  The Free Software Foundation may publish revised and/or new versions of
the GNU General Public License from time to time.  Such new versions will
be similar in spirit to the present version, but may differ in detail to
address new problems or concerns.

  Each version is given a distinguishing version number.  If the
Program specifies that a certain numbered version of the GNU General
Public License "or any later version" applies to it, you have the
option of following the terms and conditions either of that numbered
version or of any later version published by the Free Software
Foundation.  If the Program does not specify a version number of the
GNU General Public License, you may choose any version ever published
by the Free Software Foundation.

  If the Program specifies that a proxy can decide which future
versions of the GNU General Public License can be used, that proxy's
public statement of acceptance of a version permanently authorizes you
to choose that version for the Program.

  Later license versions may give you additional or different
permissions.  However, no additional obligations are imposed on any
author or copyright holder as a result of your choosing to follow a
later version.

  15. Disclaimer of Warranty.

  THERE IS NO WARRANTY FOR THE PROGRAM, TO THE EXTENT PERMITTED BY
APPLICABLE LAW.  EXCEPT WHEN OTHERWISE STATED IN WRITING THE COPYRIGHT
HOLDERS AND/OR OTHER PARTIES PROVIDE THE PROGRAM "AS IS" WITHOUT WARRANTY
OF ANY KIND, EITHER EXPRESSED OR IMPLIED, INCLUDING, BUT NOT LIMITED TO,
THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR
PURPOSE.  THE ENTIRE RISK AS TO THE QUALITY AND PERFORMANCE OF THE PROGRAM
IS WITH YOU.  SHOULD THE PROGRAM PROVE DEFECTIVE, YOU ASSUME THE COST OF
ALL NECESSARY SERVICING, REPAIR OR CORRECTION.

  16. Limitation of Liability.

  IN NO EVENT UNLESS REQUIRED BY APPLICABLE LAW OR AGREED TO IN WRITING
WILL ANY COPYRIGHT HOLDER, OR ANY OTHER PARTY WHO MODIFIES AND/OR CONVEYS
THE PROGRAM AS PERMITTED ABOVE, BE LIABLE TO YOU FOR DAMAGES, INCLUDING ANY
GENERAL, SPECIAL, INCIDENTAL OR CONSEQUENTIAL DAMAGES ARISING OUT OF THE
USE OR INABILITY TO USE THE PROGRAM (INCLUDING BUT NOT LIMITED TO LOSS OF
DATA OR DATA BEING RENDERED INACCURATE OR LOSSES SUSTAINED BY YOU OR THIRD
PARTIES OR A FAILURE OF THE PROGRAM TO OPERATE WITH ANY OTHER PROGRAMS),
EVEN IF SUCH HOLDER OR OTHER PARTY HAS BEEN ADVISED OF THE POSSIBILITY OF
SUCH DAMAGES.

  17. Interpretation of Sections 15 and 16.

  If the disclaimer of warranty and limitation of liability provided
above cannot be given local legal effect according to their terms,
reviewing courts shall apply local law that most closely approximates
an absolute waiver of all civil liability in connection with the
Program, unless a warranty or assumption of liability accompanies a
copy of the Program in return for a fee.

                     END OF TERMS AND CONDITIONS

            How to Apply These Terms to Your New Programs

  If you develop a new program, and you want it to be of the greatest
possible use to the public, the best way to achieve this is to make it
free software which everyone can redistribute and change under these terms.

  To do so, attach the following notices to the program.  It is safest
to attach them to the start of each source file to most effectively
state the exclusion of warranty; and each file should have at least
the "copyright" line and a pointer to where the full notice is found.

    <one line to give the program's name and a brief idea of what it does.>
    Copyright (C) <year>  <name of author>

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version.

    This program is distributed in the hope that it will be useful,
    but WITHOUT ANY WARRANTY; without even the implied warranty of
    MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
    GNU General Public License for more details.

    You should have received a copy of the GNU General Public License
    along with this program.  If not, see <https://www.gnu.org/licenses/>.

Also add information on how to contact you by electronic and paper mail.

  If the program does terminal interaction, make it output a short
notice like this when it starts in an interactive mode:

    <program>  Copyright (C) <year>  <name of author>
    This program comes with ABSOLUTELY NO WARRANTY; for details type `show w'.
    This is free software, and you are welcome to redistribute it
    under certain conditions; type `show c' for details.

The hypothetical commands `show w' and `show c' should show the appropriate
parts of the General Public License.  Of course, your program's commands
might be different; for a GUI interface, you would use an "about box".

  You should also get your employer (if you work as a programmer) or school,
if any, to sign a "copyright disclaimer" for the program, if necessary.
For more information on this, and how to apply and follow the GNU GPL, see
<https://www.gnu.org/licenses/>.

  The GNU General Public License does not permit incorporating your program
into proprietary programs.  If your program is a subroutine library, you
may consider it more useful to permit linking proprietary applications with
the library.  If this is what you want to do, use the GNU Lesser General
Public License instead of this License.  But first, please read
<https://www.gnu.org/licenses/why-not-lgpl.html>.
]====],
    },
    {
        source = "THIRD_PARTY_NOTICES.md",
        destination = "THIRD_PARTY_NOTICES.md",
        content = [====[# Third-party notices

Distributions produced by luainstaller can contain the Lua interpreter runtime
and Lua modules selected on the build host. The distributor remains responsible
for notices required by any additional Lua or native modules included in an
application.

## Official Lua release-qualification sources

- Copyright: Copyright © 1994–2026 Lua.org, PUC-Rio.
- License: MIT; reproduced in `.luai/licenses/Lua-MIT.txt`
- License page: https://www.lua.org/license.html

The native release matrix verifies these archives before use:

| Component | Official source | SHA-256 |
| --- | --- | --- |
| Lua 5.1.5 | https://www.lua.org/ftp/lua-5.1.5.tar.gz | `2640fc56a795f29d28ef15e13c34a47e223960b0240e8cb0a82d9b0738695333` |
| Lua 5.2.4 | https://www.lua.org/ftp/lua-5.2.4.tar.gz | `b9e2e4aad6789b3b63a056d442f7b39f0ecfca3ae0f1fc0ae4e9614401b69f4b` |
| Lua 5.3.6 | https://www.lua.org/ftp/lua-5.3.6.tar.gz | `fc5fd69bb8736323f026672b1b7235da613d7177e72558893a0bdcd320466d60` |
| Lua 5.4.9 | https://www.lua.org/ftp/lua-5.4.9.tar.gz | `2335b6c582a52654f94612bf10d2f4672805d05329aa6568b1d8cd9e5c6fb8e6` |
| Lua 5.5.1 | https://www.lua.org/ftp/lua-5.5.1.tar.gz | `1c4b4068d67061f2a2231ad2b5422e77acea1487ea9890f6320af614f4373dce` |

A generated bundle's `.luai/manifest.lua` identifies the actual Lua
major/minor ABI and runtime link mode selected from its build environment.
Distributors should additionally retain the exact provenance of the runtime
binary they provide, including downstream patches from an operating-system
vendor.

## LuaJIT runtime

LuaJIT bundles use LuaJIT 2.1, under the MIT license. Its complete copyright
notice, including the incorporated Lua license, is reproduced in
`.luai/licenses/LuaJIT-MIT.txt`. Upstream: https://luajit.org/.

The LuaJIT test matrix pins commit `2a8e017ef1ece6a95b983ffca073d30609dce7c4`
from https://github.com/LuaJIT/LuaJIT. The corresponding source archive is
https://codeload.github.com/LuaJIT/LuaJIT/tar.gz/2a8e017ef1ece6a95b983ffca073d30609dce7c4
(SHA-256 `54705d4b1de50a9c668539b9cf0dc3170d94ffdad51fafd1cf4477e498be7144`).
The bundle manifest records its selected runtime kind, version and build
configuration. Distributors should retain provenance for any downstream patches.

## Optional zlib compression

Direct-start programs built with `--compression zlib` use zlib by Jean-loup
Gailly and Mark Adler. The build uses the target toolchain's zlib headers
and library. Keep the version and license notice for the copy you use.
Upstream source and license are available at https://zlib.net/.

## luainstaller generated runtime and launcher

luainstaller is distributed under `LGPL-3.0-or-later`. Generated bundles carry
the LGPL text, the GPLv3 text incorporated by it, generated C source, and
relinking instructions under `.luai/`. See `.luai/build/RELINKING.adoc` and the
top-level project source at https://github.com/Water-Run/luainstaller.

The license texts describe the applicable legal terms. This notice is an
inventory and does not replace them.
]====],
    },
    {
        source = "docs/RELINKING.adoc",
        destination = ".luai/build/RELINKING.adoc",
        content = [====[= Relinking generated bundles
:sectanchors:

xref:../README.adoc#documentation-index[Back to documentation index]

This file accompanies generated luainstaller executables. It records
the source and practical inputs needed to replace or relink the
generated launcher under LGPL-3.0-or-later. It is not a substitute for
the license texts in `../licenses/`.

== Included material

* `launcher.c` is the exact generated launcher source used for the
  inner executable. It contains the entry and bundled Lua sources, optionally
  compressed with zlib.
* `lua_min.h` contains the Lua API declarations used by `launcher.c`.
  Keep it beside the source when compiling.
* `extractor.c`, when present in a onefile payload, is the corresponding
  source for the outer self-extractor. Its generated payload definitions
  are rebuilt from the other extracted files as described in its header.
* `generate-onefile-payload.lua` and `payload-files.lua`, when present,
  regenerate the omitted self-referential `payload.inc` from the exact
  extracted files and their recorded executable modes.
* `../manifest.lua` records the Lua ABI, target operating system and
  architecture, link mode, logical source IDs, and SHA-256 content
  hashes.
* `../licenses/LGPL-3.0-or-later.txt` and
  `../licenses/GPL-3.0-or-later.txt` contain the applicable license
  texts.

== Exporting single-file material

Run `application --luainstaller-extract DIRECTORY` with an existing directory.
The command prints the private directory containing the material. It doesn't
run the application or overwrite material you edited in an earlier export.

Direct-start programs include `no-extract.c`, `materials-export.c`, `launcher.c`
and the matching Lua declarations. Regenerate `payload.inc`, then compile
`no-extract.c` with the verified static Lua archive and the original platform
link flags. Extracting programs use `extractor.c` as shown below.

When MoonScript was used, `moon_sources/` contains the original application
inputs. The generated Lua is already embedded in `launcher.c`; relinking that
source doesn't require MoonScript. Changing MoonScript inputs requires `moonc`
and a fresh luainstaller build.

== Rebuilding a direct-start program

From the directory printed by the export command, compare the files with
`materials.files` in the build report. Each `sha256` covers the complete
original file. Check the files before adding your own library or build outputs.

. Read `relink` in `.luai/manifest.lua`. Put the matching static Lua archive
  in the export root under the name in `relink.runtime`. Its SHA-256 appears
  in `launcher.lua_runtime.content_hash`.
. Regenerate the payload with the command below. The printed digest matches
  `materials.id` for an unchanged export.
+
[source,bash]
----
lua .luai/build/generate-onefile-payload.lua . .luai/build/payload.inc
----
. Run `relink.compiler` with the entries of `relink.arguments` in order,
  each as a separate argument. The output name is `relink.output`.
  A compressed bootstrap needs the same zlib headers and static library.

The standalone generator stores complete copies of the files. The relinked
program can be larger, but it can export the same originals again.
For an explicit x86 PE 5.0 target, keep both version settings in the recipe.

== Relinking the launcher

. Use the runtime kind and Lua ABI shown in `../manifest.lua`.
  For LuaJIT, match its version, GC64 and Lua 5.2 compatibility settings too.
. Use a native compiler for the target operating system and
  architecture. Cross-compilation is outside the supported native
  relinking profile.
. Compile `launcher.c` as portable C99, link the selected Lua library
  and its platform dependencies, and preserve the loader search path
  used by the target profile.
+
For shared Lua with MSVC, also link `delayimp.lib` and pass
`/DELAYLOAD:<DLL name> /DELAY:NOBIND`. Use the runtime DLL name recorded
in `../manifest.lua` and retain the generated `lua_min.h`.
. Replace the inner executable in an onedir tree, or rebuild the onefile
  payload from that tree with the matching luainstaller source revision.
. Run the application with `LUA_PATH`, `LUA_CPATH`, and every `LUA_INIT*`
  variable cleared, then repeat its native-module tests.

Typical POSIX shape. Substitute paths and Lua libraries from the
manifest:

[source,bash]
----
cc -std=c99 -Wall -Wextra \
  launcher.c -o application $(pkg-config --cflags --libs lua)
----

If `pkg-config` is absent, replace that substitution with the explicit
matching library path. System Lua headers aren't needed. For a static
POSIX Lua archive, also link the platform libraries used by that Lua build
and export the main executable's Lua symbols. Linux commonly needs
`liblua.a -lm -ldl -Wl,-E`. FreeBSD must not receive Linux's `-ldl`.

To rebuild an extracted onefile wrapper, first regenerate its payload
include, then compile the exact extractor translation unit:

[source,bash]
----
lua .luai/build/generate-onefile-payload.lua . .luai/build/payload.inc
cc -std=c99 -Wall -Wextra \
  .luai/build/extractor.c -o application-onefile
----

On Windows, use the same MSVC or MinGW-w64 CRT profile as the original
bundle and place the matching Lua DLL beside the executable (or link the
matching static Lua archive). XP-targeted executable links must retain
subsystem 5.01 on x86 or 5.02 on x86_64; Windows 2000 targets
(`--windows-version 5.0` on x86 MinGW) must retain both OS and subsystem
versions at 5.0, in addition to using compatible APIs, CRT, and Lua library.
On macOS, the release profile links the verified static Lua archive and the
platform libraries reported by that Lua build.

== Application link inputs

Read `static_modules` from `.luai/manifest.lua`. Link each distinct
`object_path` once before Lua, then add `link_libraries` in the recorded order.
Paths start at the exported root. A C input includes both the source and its
compiled object. The object works without the project's private headers.
Supply the matching Lua archive identified by `launcher.lua_runtime`.

Link `windows_resource.object_path` into the program and any outer extractor.
For `windows_subsystem = "gui"`, use `-mwindows` with MinGW or
`/SUBSYSTEM:WINDOWS` and `/ENTRY:mainCRTStartup` with MSVC, retaining the
subsystem version. Link User32 for GUI errors, Shell32 for UTF-8 arguments
and Advapi32 for extraction. With MSVC, use `/MANIFEST:NO` when the resource
contains the application manifest. With MinGW, use `-static -static-libgcc`
for direct startup. Keep `.luai/data/` and private libraries at their recorded
destinations when rebuilding an extracting program.

== Complete project source

The preferred source for the generator, build scripts, and extractor
template is the luainstaller source tree corresponding to the version
that produced the bundle:

https://github.com/Water-Run/luainstaller

Keep that source revision, the application sources, manually included
modules, native-module sources, and the exact Lua and toolchain
provenance with any release. Third-party modules may impose additional
source and notice requirements.

xref:../README.adoc#documentation-index[Back to documentation index]
]====],
    },
    {
        source = "tools/generate-onefile-payload.lua",
        destination = ".luai/build/generate-onefile-payload.lua",
        content = [====[--[[
Regenerate payload.inc for an extracted luainstaller onefile bundle.

Usage:
    lua generate-onefile-payload.lua <extracted-root> [output]

The generated payload-files.lua is authoritative for path ordering and mode.

Author:
    WaterRun
File:
    generate-onefile-payload.lua
Date:
    2026-10-06
Updated:
    2026-10-20
]]

local root = assert(arg and arg[1], "extracted bundle root is required")
local separator = package.config:sub(1, 1)
local windows = separator == "\\"

local function normalize(value)
    value = tostring(value or ""):gsub("\\", "/")
    local prefix = value:sub(1, 1) == "/" and "/" or ""
    local parts = {}
    for part in value:gmatch("[^/]+") do
        if part == ".." then
            assert(#parts > 0, "path escapes its root")
            parts[#parts] = nil
        elseif part ~= "" and part ~= "." then
            parts[#parts + 1] = part
        end
    end
    local normalized = prefix .. table.concat(parts, "/")
    return normalized ~= "" and normalized or "."
end

local function safeRelative(value)
    value = tostring(value or ""):gsub("\\", "/")
    if value == "" or value:sub(1, 1) == "/" or value:sub(-1) == "/"
        or value:find("\0", 1, true) or value:find("//", 1, true)
        or value:match("^%a:") then
        return false
    end
    for part in value:gmatch("[^/]+") do
        if part == "." or part == ".." then return false end
    end
    return true
end

local function native(value)
    if windows then
        local converted = tostring(value):gsub("/", "\\")
        return converted
    end
    return value
end

local function join(left, right)
    return normalize(tostring(left):gsub("/+$", "") .. "/" .. tostring(right))
end

local function readFile(file_path, max_size)
    local handle, open_err = io.open(native(file_path), "rb")
    assert(handle, open_err)
    local content, read_err = handle:read(max_size and (max_size + 1) or "*a")
    local closed, close_err = handle:close()
    if max_size and content == nil and read_err == nil then content = "" end
    assert(content, read_err)
    assert(closed, close_err)
    assert(not max_size or #content <= max_size, "payload manifest exceeds 16 MiB")
    return content
end

local function writeFile(file_path, content)
    local handle, open_err = io.open(native(file_path), "wb")
    assert(handle, open_err)
    local wrote, write_err = handle:write(content)
    local flushed, flush_err = handle:flush()
    local closed, close_err = handle:close()
    assert(wrote, write_err)
    assert(flushed, flush_err)
    assert(closed, close_err)
end

-- payload-files.lua is a data file. Accept the generated table syntax without
-- loading either Lua source or bytecode, even when the material was edited.
local function parseManifest(source)
    assert(#source <= 16 * 1024 * 1024, "payload manifest exceeds 16 MiB")
    local position = 1
    local function invalid(message)
        error("invalid payload manifest at byte " .. position .. ": " .. message, 0)
    end
    local function skip()
        while position <= #source do
            if source:sub(position, position):match("%s") then
                position = position + 1
            elseif source:sub(position, position + 1) == "--" then
                position = source:find("[\r\n]", position + 2) or (#source + 1)
            else
                return
            end
        end
    end
    local function expect(token)
        skip()
        if source:sub(position, position + #token - 1) ~= token then
            invalid("expected " .. token)
        end
        position = position + #token
    end
    local function identifier()
        skip()
        local value = source:match("^([%a_][%w_]*)", position)
        if not value then invalid("expected a field name or boolean") end
        position = position + #value
        return value
    end
    local escapes = {
        a = "\a", b = "\b", f = "\f", n = "\n", r = "\r", t = "\t", v = "\v",
        ["\\"] = "\\", ['"'] = '"', ["'"] = "'",
    }
    local function quoted()
        skip()
        local delimiter = source:sub(position, position)
        if delimiter ~= '"' and delimiter ~= "'" then invalid("expected a quoted path") end
        position = position + 1
        local bytes = {}
        while position <= #source do
            local value = source:sub(position, position)
            position = position + 1
            if value == delimiter then return table.concat(bytes) end
            if value == "\r" or value == "\n" then invalid("newline in quoted path") end
            if value == "\\" then
                local escaped = source:sub(position, position)
                if escapes[escaped] then
                    value = escapes[escaped]
                    position = position + 1
                elseif escaped:match("%d") then
                    local digits = source:match("^(%d%d?%d?)", position)
                    local number = tonumber(digits)
                    if number > 255 then invalid("decimal escape exceeds one byte") end
                    value = string.char(number)
                    position = position + #digits
                elseif escaped == "x" then
                    local digits = source:sub(position + 1, position + 2)
                    if not digits:match("^%x%x$") then invalid("invalid hexadecimal escape") end
                    value = string.char(tonumber(digits, 16))
                    position = position + 3
                elseif escaped == "\n" or escaped == "\r" then
                    position = position + 1
                    if escaped == "\r" and source:sub(position, position) == "\n" then
                        position = position + 1
                    end
                    value = "\n"
                else
                    invalid("unsupported string escape")
                end
            end
            bytes[#bytes + 1] = value
        end
        invalid("unterminated quoted path")
    end
    local function separator()
        skip()
        local value = source:sub(position, position)
        if value == "," or value == ";" then
            position = position + 1
        elseif value ~= "}" then
            invalid("expected a separator or closing brace")
        end
        skip()
    end
    expect("return")
    expect("{")
    skip()
    local records = {}
    while source:sub(position, position) ~= "}" do
        expect("{")
        skip()
        local record = {}
        while source:sub(position, position) ~= "}" do
            local key = identifier()
            if key ~= "path" and key ~= "executable" then invalid("unknown field") end
            if record[key] ~= nil then invalid("duplicate field") end
            expect("=")
            if key == "path" then
                record.path = quoted()
            else
                local value = identifier()
                if value ~= "true" and value ~= "false" then invalid("expected a boolean") end
                record.executable = value == "true"
            end
            separator()
        end
        expect("}")
        if record.path == nil or record.executable == nil then invalid("missing required field") end
        records[#records + 1] = record
        separator()
    end
    expect("}")
    skip()
    if position <= #source then invalid("trailing content") end
    return records
end

local function packU32(value)
    value = value % 4294967296
    local a = math.floor(value / 16777216) % 256
    local b = math.floor(value / 65536) % 256
    local c = math.floor(value / 256) % 256
    local d = value % 256
    return string.char(a, b, c, d)
end

local function quotePosix(value)
    return "'" .. tostring(value):gsub("'", "'\\''") .. "'"
end

local function portableDigest(content)
    -- Keep relinking usable when a legacy certutil cannot select SHA-256,
    -- or no external hash program is installed. Compression follows src/hash.lua.
    local modulus = 4294967296
    local function mask32(value) return value % modulus end
    local bits = rawget(_G, "bit32")
    if not bits and _VERSION:match("^Lua 5%.[345]$") then
        bits = assert((loadstring or load)([=[
return {
    band = function(a, b) return (a & b) & 0xffffffff end,
    bxor = function(a, b) return (a ~ b) & 0xffffffff end,
}
]=], "@payload-sha256-bits"))()
    end
    if not bits then
        local nibble_and, nibble_xor = {}, {}
        for left = 0, 15 do
            for right = 0, 15 do
                local a, b, both, different, place = left, right, 0, 0, 1
                for _ = 1, 4 do
                    local low_a, low_b = a % 2, b % 2
                    if low_a == 1 and low_b == 1 then both = both + place end
                    if low_a ~= low_b then different = different + place end
                    a, b, place = math.floor(a / 2), math.floor(b / 2), place * 2
                end
                local index = left * 16 + right + 1
                nibble_and[index], nibble_xor[index] = both, different
            end
        end
        local byte_and, byte_xor = {}, {}
        for left = 0, 255 do
            for right = 0, 255 do
                local low = (left % 16) * 16 + right % 16 + 1
                local high = math.floor(left / 16) * 16 + math.floor(right / 16) + 1
                local index = left * 256 + right + 1
                byte_and[index] = nibble_and[low] + nibble_and[high] * 16
                byte_xor[index] = nibble_xor[low] + nibble_xor[high] * 16
            end
        end
        local function bitOperation(lookup, left, right)
            local result, place = 0, 1
            for _ = 1, 4 do
                local a, b = left % 256, right % 256
                result = result + lookup[a * 256 + b + 1] * place
                left, right, place = (left - a) / 256, (right - b) / 256, place * 256
            end
            return result
        end
        bits = {
            band = function(a, b) return bitOperation(byte_and, a, b) end,
            bxor = function(a, b) return bitOperation(byte_xor, a, b) end,
        }
    end
    local band, bxor = bits.band, bits.bxor
    local function bnot(value) return modulus - 1 - value end
    local function rshift(value, count) return math.floor(value / 2 ^ count) end
    local function rotateRight(value, count)
        return rshift(value, count) + (value % 2 ^ count) * 2 ^ (32 - count)
    end
    local function wordAt(value, offset)
        local a, b, c, d = value:byte(offset, offset + 3)
        return a * 16777216 + b * 65536 + c * 256 + d
    end
    local SHA256_CONSTANTS = {
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5,
        0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
        0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3,
        0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc,
        0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7,
        0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13,
        0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
        0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3,
        0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5,
        0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208,
        0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
    }

    local function portableCompressBlock(state_hash, block, offset)
        offset = offset or 1
        local words = {}
        for index = 0, 15 do
            words[index] = wordAt(block, offset + index * 4)
        end
        for index = 16, 63 do
            local previous_15 = words[index - 15]
            local previous_2 = words[index - 2]
            local sigma0 = bxor(
                bxor(rotateRight(previous_15, 7), rotateRight(previous_15, 18)),
                rshift(previous_15, 3)
            )
            local sigma1 = bxor(
                bxor(rotateRight(previous_2, 17), rotateRight(previous_2, 19)),
                rshift(previous_2, 10)
            )
            words[index] = mask32(
                words[index - 16] + sigma0 + words[index - 7] + sigma1
            )
        end

        local a, b, c, d = state_hash[1], state_hash[2], state_hash[3], state_hash[4]
        local e, f, g, h = state_hash[5], state_hash[6], state_hash[7], state_hash[8]
        for index = 0, 63 do
            local sum1 = bxor(
                bxor(rotateRight(e, 6), rotateRight(e, 11)),
                rotateRight(e, 25)
            )
            local choose = bxor(band(e, f), band(bnot(e), g))
            local temporary1 = mask32(
                h + sum1 + choose + SHA256_CONSTANTS[index + 1] + words[index]
            )
            local sum0 = bxor(
                bxor(rotateRight(a, 2), rotateRight(a, 13)),
                rotateRight(a, 22)
            )
            local majority = bxor(bxor(band(a, b), band(a, c)), band(b, c))
            local temporary2 = mask32(sum0 + majority)

            h = g
            g = f
            f = e
            e = mask32(d + temporary1)
            d = c
            c = b
            b = a
            a = mask32(temporary1 + temporary2)
        end

        state_hash[1] = mask32(state_hash[1] + a)
        state_hash[2] = mask32(state_hash[2] + b)
        state_hash[3] = mask32(state_hash[3] + c)
        state_hash[4] = mask32(state_hash[4] + d)
        state_hash[5] = mask32(state_hash[5] + e)
        state_hash[6] = mask32(state_hash[6] + f)
        state_hash[7] = mask32(state_hash[7] + g)
        state_hash[8] = mask32(state_hash[8] + h)
    end
    local state = {
        0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
        0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
    }
    local length = #content
    local padded = content .. "\128" .. string.rep("\0", (56 - (length + 1) % 64) % 64)
        .. packU32(math.floor(length / 536870912)) .. packU32((length % 536870912) * 8)
    for offset = 1, #padded, 64 do portableCompressBlock(state, padded, offset) end
    return string.format("%08x%08x%08x%08x%08x%08x%08x%08x",
        state[1], state[2], state[3], state[4], state[5], state[6], state[7], state[8])
end

local function commandDigest(file_path)
    local commands
    if windows then
        commands = {}
        if not file_path:find('["%%]') then
            commands[1] = 'certutil -hashfile "' .. native(file_path) .. '" SHA256 2>NUL'
        end
    else
        commands = {
            "sha256sum " .. quotePosix(file_path) .. " 2>/dev/null",
            "shasum -a 256 " .. quotePosix(file_path) .. " 2>/dev/null",
            "sha256 -q " .. quotePosix(file_path) .. " 2>/dev/null",
        }
    end
    for _, command in ipairs(commands) do
        local opened, pipe
        if type(io.popen) == "function" then opened, pipe = pcall(io.popen, command, "r") end
        if opened and pipe then
            local output = pipe:read("*a") or ""
            local ok = pipe:close()
            if ok then
                for digest in output:lower():gmatch("[%da-f]+") do
                    if #digest == 64 then return digest end
                end
            end
        end
    end
    return portableDigest(readFile(file_path))
end

local function cString(value)
    local escaped = {}
    value = tostring(value or "")
    for index = 1, #value do
        escaped[#escaped + 1] = string.format("\\%03o", value:byte(index))
    end
    return '"' .. table.concat(escaped) .. '"'
end

local function emitArray(index, content)
    local lines = {
        string.format("static const unsigned char luai_file_%d[] = {", index),
    }
    if #content == 0 then
        lines[#lines + 1] = "    0x00,"
    else
        for offset = 1, #content, 12 do
            local bytes = {}
            for position = offset, math.min(offset + 11, #content) do
                bytes[#bytes + 1] = string.format("0x%02x", content:byte(position))
            end
            lines[#lines + 1] = "    " .. table.concat(bytes, ", ") .. ","
        end
    end
    lines[#lines + 1] = "};"
    return table.concat(lines, "\n")
end

root = normalize(root)
local manifest_path = join(root, ".luai/build/payload-files.lua")
local records = parseManifest(readFile(manifest_path, 16 * 1024 * 1024))

local files = {}
local hash_parts = {}
local previous
for index, record in ipairs(records) do
    assert(type(record) == "table" and safeRelative(record.path),
        "payload manifest contains an unsafe path")
    assert(type(record.executable) == "boolean", "payload mode is invalid")
    assert(previous == nil or previous < record.path,
        "payload manifest is not strictly sorted")
    previous = record.path
    local content = readFile(join(root, record.path))
    files[index] = {
        path = record.path,
        content = content,
        executable = record.executable,
    }
    hash_parts[#hash_parts + 1] = packU32(#record.path)
    hash_parts[#hash_parts + 1] = record.path
    hash_parts[#hash_parts + 1] = record.executable and "\1" or "\0"
    hash_parts[#hash_parts + 1] = packU32(math.floor(#content / 4294967296))
    hash_parts[#hash_parts + 1] = packU32(#content % 4294967296)
    hash_parts[#hash_parts + 1] = content
end

local output_path = normalize(arg[2] or join(root, ".luai/build/payload.inc"))
local hash_input = output_path .. ".sha256-input"
writeFile(hash_input, table.concat(hash_parts))
local payload_id = commandDigest(hash_input)
assert(os.remove(native(hash_input)), "cannot remove SHA-256 input")

local lines = {}
for index, file in ipairs(files) do
    lines[#lines + 1] = emitArray(index, file.content)
end
lines[#lines + 1] = "#define LUAI_PAYLOAD_ID " .. cString(payload_id)
lines[#lines + 1] = "#define LUAI_FILE_COUNT " .. tostring(#files)
lines[#lines + 1] = "static const struct luai_embedded_file luai_files[] = {"
for index, file in ipairs(files) do
    lines[#lines + 1] = string.format(
        "    { %s, luai_file_%d, %d, %d },",
        cString(file.path),
        index,
        #file.content,
        file.executable and 1 or 0
    )
end
lines[#lines + 1] = "};"
writeFile(output_path, table.concat(lines, "\n\n") .. "\n")
print(payload_id)
]====],
    },
}
